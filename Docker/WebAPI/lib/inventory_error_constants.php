<?php

declare(strict_types=1);

/**
 * Error vocabulary shared by inventory pulls and credential connection tests.
 * The stored code names the repair side; only an ESXi login rejection pauses
 * an ESXi credential. The VARCHAR remains deliberately open for legacy rows.
 */
const VIRTUSPHERE_INVENTORY_ERROR_DNS = 'dns';
const VIRTUSPHERE_INVENTORY_ERROR_UNREACHABLE = 'unreachable';
// K4b: the host answered, but its management service sent an HTTP 5xx (a
// hostd outage behind rhttpproxy reads like this). Never pauses; the scheduler
// tries once more after a few minutes (esxi_inventory_attempt_due()).
const VIRTUSPHERE_INVENTORY_ERROR_HOST_ERROR = 'host_error';
const VIRTUSPHERE_INVENTORY_ERROR_CERTIFICATE = 'certificate';
const VIRTUSPHERE_INVENTORY_ERROR_TLS = 'tls';
const VIRTUSPHERE_INVENTORY_ERROR_AUTH = 'auth';
const VIRTUSPHERE_INVENTORY_ERROR_AUTHZ = 'authz';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_DNS = 'ansible_dns';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_UNREACHABLE = 'ansible_unreachable';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_AUTH = 'ansible_auth';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_HOST_IDENTITY = 'ansible_host_identity';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_AUTHZ = 'ansible_authz';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_PREFLIGHT = 'ansible_preflight';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_CONFIG = 'ansible_config';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_SFTP = 'ansible_sftp';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_TIMEOUT = 'ansible_timeout';
const VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_TRANSPORT = 'ansible_transport';
const VIRTUSPHERE_INVENTORY_ERROR_HTTP = 'http';
const VIRTUSPHERE_INVENTORY_ERROR_SSH = 'ssh';
const VIRTUSPHERE_INVENTORY_ERROR_WORKER = 'worker';
const VIRTUSPHERE_INVENTORY_ERROR_PARSE = 'parse';
const VIRTUSPHERE_INVENTORY_ERROR_CONFIG = 'config';
const VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES = [
    VIRTUSPHERE_INVENTORY_ERROR_DNS,
    VIRTUSPHERE_INVENTORY_ERROR_UNREACHABLE,
    VIRTUSPHERE_INVENTORY_ERROR_HOST_ERROR,
    VIRTUSPHERE_INVENTORY_ERROR_CERTIFICATE,
    VIRTUSPHERE_INVENTORY_ERROR_TLS,
    VIRTUSPHERE_INVENTORY_ERROR_AUTH,
    VIRTUSPHERE_INVENTORY_ERROR_AUTHZ,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_DNS,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_UNREACHABLE,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_AUTH,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_HOST_IDENTITY,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_AUTHZ,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_PREFLIGHT,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_CONFIG,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_SFTP,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_TIMEOUT,
    VIRTUSPHERE_INVENTORY_ERROR_ANSIBLE_TRANSPORT,
    VIRTUSPHERE_INVENTORY_ERROR_HTTP,
    VIRTUSPHERE_INVENTORY_ERROR_SSH,
    VIRTUSPHERE_INVENTORY_ERROR_WORKER,
    VIRTUSPHERE_INVENTORY_ERROR_PARSE,
    VIRTUSPHERE_INVENTORY_ERROR_CONFIG,
];

// Why one inventory kind has no answer although the pull itself ran; a pull
// that failed as a whole stores its category instead.
const VIRTUSPHERE_INVENTORY_OBSERVATION_UNSUPPORTED_NAME = 'unsupported_inventory_name';
const VIRTUSPHERE_INVENTORY_OBSERVATION_QUERY_INCOMPLETE = 'query_incomplete';
/** Every reason code a kind observation can carry (repo_esxi_inventory_record_kind_evidence()). */
const VIRTUSPHERE_INVENTORY_OBSERVATION_REASONS = [
    ...VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES,
    VIRTUSPHERE_INVENTORY_OBSERVATION_UNSUPPORTED_NAME,
    VIRTUSPHERE_INVENTORY_OBSERVATION_QUERY_INCOMPLETE,
];

function inventory_error_is_ansible(string $category): bool
{
    return str_starts_with($category, 'ansible_')
        && in_array($category, VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES, true);
}
function inventory_error_pauses_credential(string $category): bool
{
    return $category === VIRTUSPHERE_INVENTORY_ERROR_AUTH;
}
