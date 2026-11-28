<?php

declare(strict_types=1);

require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/layout.php';
require_once __DIR__ . '/../lib/repo/catalog.php';
require_once __DIR__ . '/../lib/repo/esxi_inventory.php';
require_once __DIR__ . '/../lib/repo/log.php';
require_once __DIR__ . '/../lib/repo/usage_evidence.php';
require_once __DIR__ . '/../lib/usage_evidence_view.php';

/** @var mysqli $connection Provided by bootstrap.php. */

// VLAN catalog is ESXi-owned (ADR-0023): read-only, synced from the ESXi
// portgroups. No create/edit; an admin cleanup-delete is kept for retired rows
// (the next successful sync re-creates a portgroup that still exists).
$user = portal_require_user($connection);
$canWrite = can('catalog.write', $user);

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    portal_guard_post($connection, $user);
    if (!$canWrite) {
        portal_forbid($connection, $user, 'catalog.write');
    }

    try {
        if (request_string($_POST, 'action') === 'delete') {
            // HA-24 / LG-13: the delete and its row share one transaction, and the row names the entry.
            $vlanId = request_int($_POST, 'vlan_id');
            repo_transaction($connection, static function () use ($connection, $vlanId, $user): void {
                $name = (string) repo_scalar($connection, 'SELECT vlan_name FROM deploy_vlan WHERE id = ? LIMIT 1', 'i', [$vlanId]);
                deleteVLAN($vlanId, $connection);
                audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_CATALOG_ITEM_DELETED, 'vlan', $vlanId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, $name === '' ? [] : ['name' => $name], (int) $user['id']);
            });
            flash_set('success', __t('vlans.flash_deleted'));
        }
    } catch (Throwable $exception) {
        flash_set('error', portal_error_message($exception));
    }
    redirect_to('vlans.php');
}

$statusFilter = request_string($_GET, 'status', 'active');
$statusFilter = in_array($statusFilter, VIRTUSPHERE_CATALOG_FILTERS, true) ? $statusFilter : 'active';

// One query, then filtered in PHP: the unfiltered set is also what tells an
// empty filter result apart from a catalog ESXi has not reported into yet.
$allRows = getVLAN($connection);
$rows = array_values(array_filter($allRows, static function (array $row) use ($statusFilter): bool {
    $retired = $row['retired_at'] !== null;
    return match ($statusFilter) {
        'retired' => $retired,
        'all' => true,
        default => !$retired,
    };
}));
$presenceReport = repo_esxi_vlan_presence_report($connection);
// Denominator for "on X of Y hosts": only credentials that ever pulled
// successfully can prove presence or absence (ADR-0023).
$eligibleHosts = $presenceReport['eligible'];
$hostTotal = count($eligibleHosts);
// F08: one VLAN's "Verwendet in" is read only when the page lists that VLAN. The
// inventory presence above is not a use; the reader counts stored assignments only.
$usageId = usage_evidence_requested_id($_GET['usage'] ?? null);
// R5/G26: the count of uses per name is the link into the section.
$vlanUseCounts = usage_evidence_vlan_use_counts($connection);
$usageRow = usage_evidence_find_row($rows, $usageId);
$usageEvidence = $usageRow !== null ? usage_evidence_vlan($connection, (string) ($usageRow['vlan_name'] ?? '')) : null;

layout_header(__t('vlans.title'), $user, 'vlans', 'packages', 'help-vlans');
?>
<div class="stack">
    <section class="panel">
        <p class="muted"><?php echo h(__t('vlans.catalog_hint')); ?></p>
        <?php if (can('credentials.manage', $user)) { ?><p><a href="credentials.php"><?php echo h(__t('vlans.link_credentials')); ?></a></p><?php } ?>
        <?php // The shared catalog filter, like os.php and packages.php. The row
              // of buttons this replaces was a third implementation of one
              // control: same tokens, a different shape, and the only one of the
              // three that could not carry further query state.
              // Static labels (not __t('vlans.status_'.$v)) so the lang catalog
              // test sees the keys; the tokens come from the shared constant. ?>
        <?php echo portal_catalog_status_filter('vlans.php', $statusFilter, [
            'label' => __t('vlans.filter_label'),
            'apply' => __t('vlans.filter_apply'),
            'active' => __t('vlans.status_active'),
            'retired' => __t('vlans.status_retired'),
            'all' => __t('vlans.status_all'),
        ]); ?>
        <div class="table-wrap" tabindex="0"><table>
            <thead><tr>
                <th><?php echo h(__t('common.name')); ?></th>
                <th><?php echo h(__t('common.status')); ?></th>
                <th><?php echo h(__t('usage_evidence.th_count')); ?></th>
                <th><?php echo h(__t('vlans.th_hosts')); ?></th>
                <th><?php echo h(__t('vlans.th_vlan_id')); ?></th>
                <?php if ($canWrite) { ?><th><?php echo h(__t('common.actions')); ?></th><?php } ?>
            </tr></thead>
            <tbody>
            <?php foreach ($rows as $row) {
                $retired = $row['retired_at'] !== null;
                $nameKey = (string) $row['vlan_name'];
                $hosts = $presenceReport['by_name'][$nameKey] ?? [];
                ?>
                <tr>
                    <td><?php echo h((string) ($row['vlan_name'] ?? '')); ?></td>
                    <td>
                        <?php echo portal_badge($retired ? 'neutral' : 'success', $retired ? __t('vlans.status_retired') : __t('vlans.status_active')); ?>
                        <?php if ($retired) { ?><span class="muted nowrap"><?php echo h(portal_format_timestamp((string) $row['retired_at'])); ?></span><?php } ?>
                    </td>
                    <td><?php echo usage_evidence_count_html($vlanUseCounts[$nameKey] ?? 0, usage_evidence_toggle_href('vlans.php', ['status' => $statusFilter], (int) $row['id']), $nameKey); ?></td>
                    <td>
                        <?php
                        // Full presence stays quiet (muted); partial presence is
                        // the operationally interesting drift signal and names
                        // the MISSING hosts (the shorter, relevant list).
                        $presentOnEligible = array_values(array_intersect($eligibleHosts, $hosts));
                        $missingHosts = array_values(array_diff($eligibleHosts, $hosts));
                        if ($hosts === []) {
                            echo '<span class="muted">' . h(__t('vlans.no_hosts')) . '</span>';
                        } elseif ($hostTotal === 0) {
                            echo h(implode(', ', $hosts));
                        } elseif ($missingHosts === []) {
                            echo '<span class="muted">' . h(__t($hostTotal === 1 ? 'vlans.hosts_all_one' : 'vlans.hosts_all_many', ['total' => $hostTotal])) . '</span>';
                        } else {
                            echo portal_badge('warning', __t('vlans.hosts_partial', ['count' => count($presentOnEligible), 'total' => $hostTotal])) . ' ';
                            echo '<span class="muted">' . h(__t('vlans.hosts_missing', ['hosts' => implode(', ', $missingHosts)])) . '</span>';
                        }
                        ?>
                    </td>
                    <td>
                        <?php
                        // VLAN-ID consistency: same name must mean the same
                        // network everywhere. Different integer IDs across
                        // hosts are a probable misconfiguration (danger);
                        // trunks/ranges never enter the comparison.
                        $idMap = $presenceReport['ids'][$nameKey] ?? [];
                        $trunkHosts = $presenceReport['trunks'][$nameKey] ?? [];
                        if ($idMap === [] && $trunkHosts === []) {
                            echo portal_empty_value();
                        } elseif (count($idMap) > 1) {
                            ksort($idMap);
                            $parts = [];
                            foreach ($idMap as $vlanId => $idHosts) {
                                $parts[] = __t('vlans.vlan_id_one_hosts', ['id' => $vlanId, 'hosts' => implode(', ', $idHosts)]);
                            }
                            echo portal_badge('danger', __t('vlans.vlan_id_mismatch')) . ' ';
                            echo '<span class="muted">' . h(implode('; ', $parts)) . '</span>';
                        } else {
                            $bits = [];
                            if ($idMap !== []) {
                                $bits[] = __t('vlans.vlan_id_one', ['id' => array_key_first($idMap)]);
                            }
                            if ($trunkHosts !== []) {
                                $bits[] = __t('vlans.vlan_id_trunk', ['hosts' => implode(', ', $trunkHosts)]);
                            }
                            echo '<span class="muted">' . h(implode('; ', $bits)) . '</span>';
                        }
                        ?>
                    </td>
                    <?php if ($canWrite) { ?>
                        <td class="actions">
                            <?php if ($retired) { ?>
                                <form class="inline-form" method="post" action="vlans.php">
                                    <?php echo csrf_field(); ?>
                                    <input type="hidden" name="action" value="delete">
                                    <input type="hidden" name="vlan_id" value="<?php echo h((string) $row['id']); ?>">
                                    <button class="button button-danger" type="submit" data-confirm="<?php echo h(__t('vlans.confirm_delete', ['name' => (string) ($row['vlan_name'] ?? '')])); ?>"><?php echo h(__t('common.delete')); ?></button>
                                </form>
                            <?php } else { ?>
                                <?php echo portal_empty_value(); ?>
                            <?php } ?>
                        </td>
                    <?php } ?>
                </tr>
                <?php if ($usageEvidence !== null && (int) $row['id'] === $usageId) { echo usage_evidence_expansion_row(usage_evidence_anchor($usageId), $canWrite ? 6 : 5, usage_evidence_section_html($usageEvidence, can('deploy.run', $user), true)); } ?>
            <?php } ?>
            <?php if ($rows === []) { ?><tr><td class="table-empty" colspan="<?php echo $canWrite ? 6 : 5; ?>"><?php echo portal_catalog_empty_state('vlans.php', $statusFilter, $allRows !== [], [
                'empty' => __t('vlans.empty_catalog'),
                'empty_filtered' => __t('vlans.empty_filtered'),
                'show_all' => __t('vlans.show_all'),
            ]); ?></td></tr><?php } ?>
            </tbody>
        </table></div>
    </section>
</div>
<?php layout_footer(); ?>
