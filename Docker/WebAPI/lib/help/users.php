<?php
// Help panel partial, included by portal/help.php. Uses $canUsers from the page
// scope. Not directly reachable (nginx denies /lib/).
declare(strict_types=1);

require_once __DIR__ . '/../directory_constants.php';

// The two password sentences quote the *configured* minimum, not the 12 the
// policy happens to default to: an admin who raised it would otherwise read a
// help text that contradicts the form. portal/help.php requires the module.
$passwordMinLength = password_policy_min_length(db());
?>
    <div class="stack" id="panel-users" role="tabpanel" aria-labelledby="tab-users" tabindex="0" data-tab-panel>
        <section class="panel" id="help-roles">
            <h2><?php echo h(__t('help_users.roles_heading')); ?></h2>
            <p><?php echo h(__t('help_users.roles_p1')); ?></p>
            <div class="table-wrap"><table>
                <thead>
                    <tr>
                        <th><?php echo h(__t('help_users.roles_matrix_th_feature')); ?></th>
                        <th><?php echo h(role_label(VIRTUSPHERE_ROLE_USER)); ?></th>
                        <th><?php echo h(role_label(VIRTUSPHERE_ROLE_ADMIN)); ?></th>
                    </tr>
                </thead>
                <tbody>
                    <tr>
                        <td><?php echo h(__t('help_users.roles_matrix_view')); ?></td>
                        <td><?php echo portal_badge('success', __t('common.yes')); ?></td>
                        <td><?php echo portal_badge('success', __t('common.yes')); ?></td>
                    </tr>
                    <tr>
                        <td><?php echo h(__t('help_users.roles_matrix_export')); ?></td>
                        <td><?php echo portal_badge('success', __t('common.yes')); ?></td>
                        <td><?php echo portal_badge('success', __t('common.yes')); ?></td>
                    </tr>
                    <?php foreach (VIRTUSPHERE_PERMISSIONS as $permission): ?>
                        <tr>
                            <td><?php echo h(__t('help_users.perm_' . str_replace('.', '_', $permission))); ?></td>
                            <?php foreach ([VIRTUSPHERE_ROLE_USER, VIRTUSPHERE_ROLE_ADMIN] as $matrixRole): ?>
                                <?php $allowed = role_has_permission($matrixRole, $permission); ?>
                                <td><?php echo portal_badge($allowed ? 'success' : 'neutral', $allowed ? __t('common.yes') : __t('common.no')); ?></td>
                            <?php endforeach; ?>
                        </tr>
                    <?php endforeach; ?>
                </tbody>
            </table></div>
        </section>

        <?php if ($canUsers): ?>
        <section class="panel" id="help-users">
            <h2><?php echo h(__t('help_users.usersmgmt_heading')); ?></h2>
            <p><?php echo h(__t('help_users.usersmgmt_p1')); ?></p>
        </section>

        <section class="panel" id="help-user-create">
            <h2><?php echo h(__t('help_users.usersmgmt_create_heading')); ?></h2>
            <p><?php echo h(__t('help_users.usersmgmt_create_p1', ['min' => $passwordMinLength])); ?></p>
            <p><?php echo h(__t('help_users.usersmgmt_create_p2')); ?></p>
        </section>

        <section class="panel" id="help-user-actions">
            <h2><?php echo h(__t('help_users.usersmgmt_actions_heading')); ?></h2>
            <ul>
                <li><?php echo h(__t('help_users.usersmgmt_action_role')); ?></li>
                <li><?php echo h(__t('help_users.usersmgmt_action_email')); ?></li>
                <li><?php echo h(__t('help_users.usersmgmt_action_active')); ?></li>
                <li><?php echo h(__t('help_users.usersmgmt_action_reset', ['min' => $passwordMinLength])); ?></li>
            </ul>
        </section>

        <section class="panel" id="help-user-safety">
            <h2><?php echo h(__t('help_users.usersmgmt_safety_heading')); ?></h2>
            <ul>
                <li><?php echo h(__t('help_users.usersmgmt_safety_1')); ?></li>
                <li><?php echo h(__t('help_users.usersmgmt_safety_2')); ?></li>
                <?php // HT1: the exception follows the rule it restricts, before the lock paragraphs. ?>
                <li><?php echo h(__t('help_users.usersmgmt_safety_4')); ?></li>
                <li>
                    <p><?php echo h(__t('help_users.usersmgmt_safety_3', ['limit' => VIRTUSPHERE_LOGIN_USER_FAILURE_LIMIT, 'minutes' => VIRTUSPHERE_LOGIN_FAILURE_WINDOW_MINUTES])); ?></p>
                    <p><?php echo h(__t('help_users.usersmgmt_safety_3_b')); ?></p>
                    <p><?php echo h(__t('help_users.usersmgmt_safety_3_c')); ?></p>
                    <p><?php echo h(__t('help_users.usersmgmt_safety_3_d', ['limit' => VIRTUSPHERE_LOGIN_IP_FAILURE_LIMIT, 'minutes' => VIRTUSPHERE_LOGIN_FAILURE_WINDOW_MINUTES])); ?></p>
                </li>
            </ul>
            <?php echo help_subheading('help_users.audit_heading'); ?>
            <p><?php echo h(__t('help_users.usersmgmt_audit_p1')); ?></p>
            <?php // Etappe 15: how the log page is searched. The retention
                  // asymmetry is named here as well as on the page itself,
                  // because this is where somebody reads BEFORE they look. ?>
            <p><?php echo h(__t('help_users.usersmgmt_audit_filter')); ?></p>
            <p><?php echo h(__t('help_users.usersmgmt_audit_correlation')); ?></p>
            <p><?php echo h(__t('help_users.usersmgmt_audit_correlation_b', [
                'audit_days' => VIRTUSPHERE_LOG_RETENTION_DAYS,
                'security_days' => VIRTUSPHERE_LOG_RETENTION_SECURITY_DAYS,
                'job_days' => VIRTUSPHERE_DEPLOY_JOB_LOG_RETENTION_DAYS,
            ])); ?></p>
        </section>

        <section class="panel" id="help-directory">
            <h2><?php echo h(__t('help_users.directory_heading')); ?></h2>
            <p><?php echo h(__t('help_users.directory_p1')); ?></p>
            <ol>
                <li><?php echo h(__t('help_users.directory_step_config')); ?></li>
                <li><?php echo h(__t('help_users.directory_step_controller')); ?></li>
                <li><?php echo h(__t('help_users.directory_step_import')); ?></li>
                <li><?php echo h(__t('help_users.directory_step_enable')); ?></li>
            </ol>
            <p><?php echo h(__t('help_users.directory_controller_change')); ?></p>
            <p><?php echo h(__t('help_users.directory_breakglass')); ?></p>
        </section>

        <section class="panel" id="help-directory-troubleshooting">
            <h2><?php echo h(__t('help_users.directory_troubleshooting_heading')); ?></h2>
            <ul>
                <li><?php echo h(__t('help_users.directory_troubleshooting_tls')); ?></li>
                <li><?php echo h(__t('help_users.directory_troubleshooting_bind')); ?></li>
                <li><?php echo h(__t('help_users.directory_troubleshooting_session', [
                    'recheck' => intdiv(VIRTUSPHERE_DIRECTORY_SESSION_RECHECK_SECONDS, 60),
                    'grace' => intdiv(VIRTUSPHERE_DIRECTORY_SESSION_GRACE_SECONDS, 60),
                ])); ?></li>
                <li><?php echo h(__t('help_users.directory_troubleshooting_restore')); ?></li>
            </ul>
        </section>
        <?php endif; ?>
    </div>
