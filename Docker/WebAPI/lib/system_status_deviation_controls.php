<?php

declare(strict_types=1);

require_once __DIR__ . '/system_status_deviation_view.php';
require_once __DIR__ . '/system_status_urls.php';
// portal_filter_buttons() / portal_back_link() (R5).
require_once __DIR__ . '/layout_presenters.php';

function system_status_render_deviation_evidence(?array $report): void
{
    if ($report === null) {
        return;
    }
    if (!empty($report['has_evidence'])) {
        ?><p class="muted"><?php echo h(__t(!empty($report['fully_current']) ? 'system_status.dev_evidence_current' : (!empty($report['fully_evaluable']) ? 'system_status.dev_evidence_historical' : 'system_status.dev_evidence_partial'))); ?></p><?php
    }
    $labels = [
        VIRTUSPHERE_INVENTORY_KIND_DATACENTER => __t('system_status.inv_th_datacenters'),
        VIRTUSPHERE_INVENTORY_KIND_DATASTORE => __t('system_status.inv_th_datastores'),
        VIRTUSPHERE_INVENTORY_KIND_NETWORK => __t('system_status.inv_th_networks'),
    ];
    $facts = [];
    foreach ((array) ($report['kinds'] ?? []) as $kind => $fact) {
        $state = !empty($fact['current']) ? 'current' : (!empty($fact['qualified']) ? 'historical' : 'unavailable');
        $facts[] = [
            'label' => (string) ($labels[$kind] ?? $kind),
            'html' => h(__t('system_status.dev_evidence_kind_' . $state)) . ' · ' . system_status_fact_time($fact['last_observed_at'] ?? null),
        ];
    }
    if ($facts !== []) {
        echo system_status_fact_list($facts);
    }
}

/** @param array<string,mixed>|null $report @param array<string,mixed> $user */
function system_status_render_deviation_unavailable(?array $report, array $user): void
{
    if ($report === null) {
        ?><p class="muted"><?php echo h(__t('system_status.dev_no_inventory')); ?></p><?php
        return;
    }

    if ((int) ($report['source_count'] ?? 0) === 0) {
        ?><p class="muted"><?php echo h(__t('system_status.dev_no_sources')); ?><?php if (can('credentials.manage', $user)) { ?> <a href="credentials.php"><?php echo h(__t('system_status.inv_configure_credentials')); ?></a><?php } ?></p><?php
        return;
    }

    ?><p class="muted"><?php echo h(__t('system_status.dev_no_qualified_evidence')); ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI)); ?>"><?php echo h(__t('system_status.dev_open_inventory_evidence')); ?></a></p><?php
}

/** @param array<string,mixed> $view @param array<string,mixed>|null $report */
function system_status_deviation_empty_message(array $view, ?array $report): string
{
    if ((int) ($view['total'] ?? 0) === 0
        && (($view['filter'] ?? 'all') !== 'all' || ($view['query'] ?? '') !== '')
    ) {
        return __t('system_status.dev_filter_none');
    }
    if (!empty($report['fully_current'])) {
        return __t('system_status.dev_none');
    }
    return __t(!empty($report['fully_evaluable'])
        ? 'system_status.dev_none_historical'
        : 'system_status.dev_none_partial');
}

function system_status_render_deviation_filters(array $view, array $query): void
{
    ?>
    <form class="inline-form" method="get" action="system_status.php">
        <?php if (isset($query['inventory'])) { ?><input type="hidden" name="inventory" value="<?php echo h((string) $query['inventory']); ?>"><?php } ?>
        <label class="filter-field"><?php echo h(__t('system_status.dev_filter_kind')); ?><select name="deviation_kind">
            <?php foreach (VIRTUSPHERE_SYSTEM_STATUS_DEVIATION_FILTERS as $filter) { ?><option value="<?php echo h($filter); ?>"<?php echo $view['filter'] === $filter ? ' selected' : ''; ?>><?php echo h(__t('system_status.dev_filter_' . $filter)); ?></option><?php } ?>
        </select></label>
        <label class="filter-field"><?php echo h(__t('system_status.dev_filter_query')); ?><input name="deviation_q" maxlength="100" value="<?php echo h((string) $view['query']); ?>"></label>
        <?php // Two fields, one of them free text: the filter carries its reset (R5/G25),
              // which keeps only the inventory the page was opened with. ?>
        <?php $deviationFiltered = $view['filter'] !== VIRTUSPHERE_SYSTEM_STATUS_DEVIATION_FILTERS[0] || (string) $view['query'] !== ''; ?>
        <?php echo portal_filter_buttons(
            __t('system_status.dev_filter_apply'),
            $deviationFiltered ? system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEVIATIONS, isset($query['inventory']) ? ['inventory' => (string) $query['inventory']] : []) : null,
            __t('common.filter_reset')
        ); ?>
    </form>
    <p class="muted"><?php echo h(__t('system_status.dev_filter_result', ['count' => (int) $view['total']])); ?></p>
    <?php
}

function system_status_render_deviation_pagination(array $view, array $query): void
{
    if ((int) $view['pages'] <= 1) {
        return;
    }
    ?>
    <nav class="pagination" aria-label="<?php echo h(__t('system_status.dev_pagination')); ?>">
        <?php if ((int) $view['page'] > 1) { ?><a class="button button-secondary" href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEVIATIONS, array_merge($query, ['deviation_page' => (int) $view['page'] - 1]))); ?>"><?php echo h(__t('system_status.dev_previous')); ?></a><?php } ?>
        <span class="pagination-info"><?php echo h(__t('system_status.dev_page_info', ['page' => (int) $view['page'], 'pages' => (int) $view['pages']])); ?></span>
        <?php if ((int) $view['page'] < (int) $view['pages']) { ?><a class="button button-secondary" href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEVIATIONS, array_merge($query, ['deviation_page' => (int) $view['page'] + 1]))); ?>"><?php echo h(__t('system_status.dev_next')); ?></a><?php } ?>
    </nav>
    <?php
}
