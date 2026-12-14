<?php
// Help-page helper (R17), required by the system status help panel
// lib/help/system_status.php, which would pass the 400-line budget with it. It
// lives beside lib/help_page.php and not in lib/help/, because that directory
// holds exactly the registered panel partials (HelpAnchorContractTest,
// PortalClosureSource). Not directly reachable (nginx denies /lib/).
//
// One row per inventory error category: the code, the sentence the portal shows
// for it (connection_error_message(), with an example host and status) and the
// measure from the help catalog.
declare(strict_types=1);

/** @param array<string,int> $fixParams numbers a measure states, from their owners */
function help_esxi_cause_table(array $fixParams): void
{
    ?>
            <?php echo help_subheading('help_system_status.esxi_cause_heading'); ?>
            <p><?php echo h(__t('help_system_status.esxi_cause_p1')); ?></p>
            <div class="table-wrap"><table>
                <thead><tr><th><?php echo h(__t('help_system_status.esxi_cause_th_cause')); ?></th><th><?php echo h(__t('help_system_status.esxi_cause_th_meaning')); ?></th><th><?php echo h(__t('help_system_status.esxi_cause_th_fix')); ?></th></tr></thead>
                <tbody>
                <?php foreach (VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES as $causeCode): ?>
                    <tr>
                        <td><code><?php echo h($causeCode); ?></code></td>
                        <td><?php echo h(connection_error_message($causeCode, ['host' => __t('help_system_status.esxi_cause_host_placeholder'), 'status' => '502'])); ?></td>
                        <td><?php echo h(__t('help_system_status.esxi_cause_fix_' . $causeCode, $fixParams)); ?></td>
                    </tr>
                <?php endforeach; ?>
                </tbody>
            </table></div>
    <?php
}
