<?php

declare(strict_types=1);

require_once __DIR__ . '/deploy_recovery_actions.php';

require_once __DIR__ . '/ansible.php';
require_once __DIR__ . '/deploy_form_state.php';
require_once __DIR__ . '/deploy_blockers.php';
require_once __DIR__ . '/deploy_network_blockers.php';
require_once __DIR__ . '/deploy_page.php';
require_once __DIR__ . '/deploy_storage.php';
require_once __DIR__ . '/deploy_urls.php';
require_once __DIR__ . '/repo/deploy_jobs.php';
require_once __DIR__ . '/repo/missions.php';

/**
 * Dispatches the guarded deploy POST and returns the schedule preview when the
 * request deliberately falls through to a render. Every successful mutation
 * redirects, so the page shell has no action-specific branch.
 *
 * @param array<string,mixed> $user
 * @return null|array<string,mixed>
 */
function deploy_handle_post(mysqli $connection, array $user, int $selectedMissionId): ?array
{
    $redirectBase = 'deploy.php' . ($selectedMissionId > 0 ? '?mission_id=' . $selectedMissionId : '');

    try {
        $action = request_string($_POST, 'action');
        // The per-job recovery actions post here like the cancel form on the
        // same page, so the job log keeps one POST target. They own their own
        // permission and audit line.
        if (in_array($action, VIRTUSPHERE_DEPLOY_RECOVERY_ACTIONS, true)) {
            deploy_handle_recovery_action($connection, $user, $action);
        }
        if ($action === 'check') {
            // Read-only no-JavaScript refresh. deploy_form_state() reads this
            // POST directly, and the normal view model recomputes the complete
            // queue decision. No preview, redirect, audit or job write occurs.
            return null;
        }
        if ($action === 'open_remedy') {
            $draft = is_array($_POST['draft'] ?? null) ? $_POST['draft'] : null;
            if ($draft === null) {
                throw new ValidationException([], __t('portal.invalid_request'));
            }
            $queueInput = deploy_queue_normalize_input($draft);
            $code = request_string($_POST, 'remedy_code');
            $candidates = array_merge(
                deploy_queue_blockers($connection, $queueInput),
                deploy_queue_warnings($connection, $queueInput)
            );
            foreach ($candidates as $candidate) {
                if ((string) ($candidate['code'] ?? '') !== $code) {
                    continue;
                }
                $remedy = deploy_blocker_action_for_user($candidate, $user);
                if ($remedy !== null && (string) ($remedy['type'] ?? '') === 'link') {
                    deploy_form_draft_store($draft);
                    redirect_to((string) $remedy['url']);
                }
            }
            throw new ValidationException([], __t('portal.invalid_request'));
        }
        if ($action === 'start') {
            $queueInput = deploy_queue_normalize_input($_POST);
            $missionIdPost = $queueInput['mission_id'];
            $esxiId = $queueInput['credential_esxi_id'];
            $ansibleId = $queueInput['credential_ansible_id'];
            $mode = $queueInput['mode'];
            $payloadData = [
                'mode' => $mode,
                'verbose' => $queueInput['verbose'],
                'vm_ids' => $queueInput['vm_ids'],
                'powercycle_wait' => $queueInput['powercycle_wait'],
                'start_wait' => $queueInput['start_wait'],
            ];
            $schedule = deploy_parse_schedule($queueInput);
            $confirmed = ($_POST['confirmed'] ?? '') === '1';

            deploy_assert_queue_unblocked($connection, $queueInput);

            // K17 (FM-E1): a Create that would build bound VMs anew on another
            // host is queued only after a server-side confirmation step, so
            // the warning stands before the job exists, with or without
            // JavaScript. It reuses the schedule preview's confirm form.
            $hostMoves = $confirmed ? [] : deploy_queue_host_moves($connection, $queueInput);
            if (($schedule['has_schedule'] || $hostMoves !== []) && !$confirmed) {
                $previewMission = repo_get_mission($connection, $missionIdPost);
                $previewRows = deploy_preview_rows($connection, $missionIdPost, $payloadData, $schedule);

                return [
                    'schedule' => $schedule,
                    'host_moves' => $hostMoves,
                    'rows' => $previewRows['rows'],
                    'skipped_vms' => $previewRows['skipped_vms'],
                    'storage' => $previewMission !== null && $previewRows['eligible_vm_ids'] !== []
                        ? ansible_storage_by_datastore($previewMission, deploy_selected_vms(getVMs($connection, $missionIdPost), $previewRows['eligible_vm_ids']))
                        : [],
                    'capacity' => deploy_datastore_capacity($connection, $esxiId),
                ];
            }

            if ($schedule['stagger'] !== null) {
                // Same normalized blocker list as the page and live endpoint,
                // immediately before the repository performs its locking gate.
                deploy_assert_queue_unblocked($connection, $queueInput);
                // One transaction for the group and its audit row (MECM plan
                // decision 32): a failed audit rolls the queued jobs back.
                $result = repo_transaction($connection, static function () use ($connection, $missionIdPost, $user, $esxiId, $ansibleId, $payloadData, $schedule): array {
                    $result = repo_enqueue_deploy_group($connection, $missionIdPost, (int) $user['id'], $esxiId, $ansibleId, $payloadData, $schedule['base_utc'], $schedule['stagger']);
                    audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_QUEUED, 'deploy_group', (string) $result['group_id'], VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
                        'mission_id' => $missionIdPost,
                        'job_count' => (int) $result['count'],
                        'scheduled' => $schedule['base_utc'] !== null,
                    ], (int) $user['id']);

                    return $result;
                });
                $groupMessage = __t('deploy.flash_group_queued', ['count' => $result['count']]);
                if ($result['skipped_vm_ids'] !== []) {
                    $skipCount = count($result['skipped_vm_ids']);
                    $groupMessage .= ' ' . __t($skipCount === 1 ? 'deploy.uncreated_vm_skipped_one' : 'deploy.uncreated_vm_skipped_many', ['count' => $skipCount]);
                }
                flash_set('success', $groupMessage, '', [
                    'url' => deploy_mission_url($missionIdPost) . '#deploy-jobs',
                    'label' => __t('deploy.flash_open_jobs'),
                ]);
                redirect_to($redirectBase);
            }

            deploy_assert_queue_unblocked($connection, $queueInput);
            $jobId = repo_transaction($connection, static function () use ($connection, $missionIdPost, $user, $esxiId, $ansibleId, $payloadData, $schedule): int {
                $jobId = repo_create_deploy_job($connection, $missionIdPost, (int) $user['id'], $esxiId, $ansibleId, $payloadData, $schedule['base_utc']);
                audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_QUEUED, 'deploy_job', $jobId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
                    'mission_id' => $missionIdPost,
                    'scheduled' => $schedule['base_utc'] !== null,
                ], (int) $user['id']);

                return $jobId;
            });
            $queuedJob = repo_deploy_job($connection, $jobId);
            $queuedPayload = is_array($queuedJob) ? json_decode((string) ($queuedJob['payload_json'] ?? '{}'), true) : null;
            $skipCount = is_array($queuedPayload) ? count(deploy_job_normalize_vm_ids($queuedPayload['skipped_vm_ids'] ?? [])) : 0;
            if ($schedule['base_utc'] !== null) {
                $scheduledMessage = __t('deploy.flash_scheduled', ['id' => $jobId]);
                if ($skipCount > 0) {
                    $scheduledMessage .= ' ' . __t($skipCount === 1 ? 'deploy.uncreated_vm_skipped_one' : 'deploy.uncreated_vm_skipped_many', ['count' => $skipCount]);
                }
                flash_set('success', $scheduledMessage, '', [
                    'url' => deploy_job_log_url($jobId),
                    'label' => __t('deploy.flash_open_job_log'),
                ]);
                redirect_to($redirectBase);
            }
            $queuedMessage = __t('deploy.flash_queued', ['id' => $jobId]);
            if ($skipCount > 0) {
                $queuedMessage .= ' ' . __t($skipCount === 1 ? 'deploy.uncreated_vm_skipped_one' : 'deploy.uncreated_vm_skipped_many', ['count' => $skipCount]);
            }
            flash_set('success', $queuedMessage, '', [
                'url' => deploy_job_log_url($jobId),
                'label' => __t('deploy.flash_open_job_log'),
            ]);
            redirect_to(deploy_job_log_url($jobId));
        }

        if ($action === 'cancel') {
            $jobId = request_int($_POST, 'job_id');
            $job = repo_deploy_job($connection, $jobId);
            if ($job !== null) {
                $redirectBase = deploy_job_cancel_redirect_url($job, request_string($_POST, 'origin'));
            }
            $cancelOutcome = repo_transaction($connection, static function () use ($connection, $jobId, $user): string {
                $cancelOutcome = repo_cancel_deploy_job($connection, $jobId, (int) $user['id']);
                if ($cancelOutcome === VIRTUSPHERE_DEPLOY_STATUS_CANCELLING) {
                    audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CANCEL_REQUESTED, 'deploy_job', $jobId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [], (int) $user['id']);
                } else {
                    audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CANCELLED, 'deploy_job', $jobId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
                        'action' => 'cancelled',
                    ], (int) $user['id']);
                }

                return $cancelOutcome;
            });
            if ($cancelOutcome === VIRTUSPHERE_DEPLOY_STATUS_CANCELLING) {
                flash_set('success', __t('deploy.flash_cancel_requested'), '', [
                    'url' => deploy_job_log_url($jobId),
                    'label' => __t('deploy.flash_open_job_log'),
                ]);
            } else {
                flash_set('success', __t('deploy.flash_cancelled'), '', [
                    'url' => deploy_job_log_url($jobId),
                    'label' => __t('deploy.flash_open_job_log'),
                ]);
            }
            redirect_to($redirectBase);
        }

        if ($action === 'cancel_group') {
            $groupId = request_string($_POST, 'group_id');
            $count = repo_transaction($connection, static function () use ($connection, $groupId, $user): int {
                $count = repo_cancel_deploy_group($connection, $groupId, (int) $user['id']);
                audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CANCELLED, 'deploy_group', $groupId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
                    'action' => 'cancelled',
                    'job_count' => $count,
                ], (int) $user['id']);

                return $count;
            });
            flash_set('success', __t('deploy.flash_group_cancelled', ['count' => $count]));
            redirect_to($redirectBase);
        }

        if ($action === 'retry') {
            $jobId = request_int($_POST, 'job_id');
            if (request_string($_POST, 'origin') === VIRTUSPHERE_DEPLOY_JOB_ORIGIN_LOG) {
                $redirectBase = deploy_job_log_url($jobId);
            }
            $newJobId = repo_transaction($connection, static function () use ($connection, $jobId, $user): int {
                $newJobId = repo_retry_deploy_job($connection, $jobId, (int) $user['id']);
                audit_event_required($connection, VIRTUSPHERE_AUDIT_EVENT_DEPLOY_RETRIED, 'deploy_job', $newJobId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
                    'retry_of_job_id' => $jobId,
                ], (int) $user['id']);

                return $newJobId;
            });
            flash_set('success', __t('deploy.flash_retried', ['id' => $newJobId]), '', [
                'url' => deploy_job_log_url($newJobId),
                'label' => __t('deploy.flash_open_job_log'),
            ]);
            redirect_to(deploy_job_log_url($newJobId));
        }

        redirect_to($redirectBase);
    } catch (DeployRetryBlockedException) {
        flash_set('error', __t('deploy.retry_blocked'), '', [
            'url' => help_url('deploy', 'help-deploy-retry'),
            'label' => __t('help.link_deploy_retry'),
        ]);
        redirect_to($redirectBase);
    } catch (VmIdentityConflictException $exception) {
        form_remember('schedule', $_POST, []);
        flash_set('error', __t('deploy.identity_conflict_flash', [
            'names' => implode(', ', array_column($exception->conflicts(), 'vm_name')),
        ]));
        redirect_to($redirectBase);
    } catch (ValidationException $exception) {
        form_remember('schedule', $_POST, $exception->errors());
        flash_portal_error($exception, $user);
        redirect_to($redirectBase);
    } catch (Throwable $exception) {
        form_remember('schedule', $_POST, []);
        flash_portal_error($exception, $user);
        redirect_to($redirectBase);
    }
}
