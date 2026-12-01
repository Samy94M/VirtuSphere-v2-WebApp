<?php

declare(strict_types=1);

require_once __DIR__ . '/../constants.php';
require_once __DIR__ . '/../defaults.php';
require_once __DIR__ . '/../validate.php';
require_once __DIR__ . '/helpers.php';

/**
 * What a mission or template save is refused for: the rules of its name and the
 * refusal that names several errors at once (NB-B). Loaded by missions.php, whose
 * repo_validate_mission_values() owns the other columns. Nothing here writes.
 */

/**
 * PowerShell wildcard characters. A mission name becomes the name of its MECM
 * collection, and the MECM cmdlets evaluate -Name as a pattern (AU2, K-02).
 */
const VIRTUSPHERE_MISSION_NAME_WILDCARDS = '*?[]';
/** HTML mirror of the whitespace and wildcard rules; valid under the browser's "v" flag. */
const VIRTUSPHERE_MISSION_NAME_INPUT_PATTERN = '[^\s*?\[\]]+';

function mission_name_has_wildcard(string $name): bool
{
    return strpbrk($name, VIRTUSPHERE_MISSION_NAME_WILDCARDS) !== false;
}

/**
 * The HTML pattern of a name field. A form that edits a row stored before the
 * wildcard rule keeps the whitespace half only: the browser must not block a
 * save that leaves the name alone, and the server still refuses a changed one.
 */
function mission_name_input_pattern(string $storedName = ''): string
{
    return mission_name_has_wildcard($storedName) ? '\S+' : VIRTUSPHERE_MISSION_NAME_INPUT_PATTERN;
}

/** Whether the row still carries exactly this name, so saving it is no rename. */
function repo_mission_name_is_stored(mysqli $db, string $name, int $missionId): bool
{
    if ($missionId <= 0) {
        return false;
    }
    $row = repo_fetch_one($db, 'SELECT mission_name FROM deploy_missions WHERE id = ? LIMIT 1', 'i', [$missionId]);

    return $row !== null && trim((string) $row['mission_name']) === $name;
}

function repo_mission_name_exists(mysqli $db, string $name, int $excludeMissionId = 0): bool
{
    if ($excludeMissionId > 0) {
        $row = repo_fetch_one($db, 'SELECT id FROM deploy_missions WHERE mission_name = ? AND id <> ? LIMIT 1', 'si', [$name, $excludeMissionId]);
    } else {
        $row = repo_fetch_one($db, 'SELECT id FROM deploy_missions WHERE mission_name = ? LIMIT 1', 's', [$name]);
    }

    return $row !== null;
}

// Missions and templates share deploy_missions; the template prefix is the only
// marker that separates them. Validation messages derive their wording from that
// same rule, so a template form never reports a "mission name" problem.
function repo_mission_name_label(string $missionName): string
{
    return mission_name_is_template(trim($missionName))
        ? validator_label('template_name', 'Template name')
        : validator_label('mission_name', 'Mission name');
}

/**
 * Every problem of one mission or template name. Uniqueness is looked up only
 * when the form of the name is valid. The wildcard rule applies to a new or
 * changed name; a stored one keeps saving unchanged (no migration renames it).
 *
 * @return list<string>
 */
function repo_mission_name_problems(mysqli $db, string $name, int $excludeMissionId): array
{
    $label = repo_mission_name_label($name);
    $problems = [];
    $validator = new Validator();
    $validator->requireString('mission_name', $name, $label, 255);
    try {
        $validator->throwIfInvalid();
    } catch (ValidationException $exception) {
        $problems = array_values($exception->errors());
    }
    if (preg_match('/\s/', $name) === 1) {
        $problems[] = validator_text('validate.name_no_spaces', ':field must not contain spaces.', ['field' => $label]);
    }
    if (mission_name_has_wildcard($name) && !repo_mission_name_is_stored($db, $name, $excludeMissionId)) {
        $problems[] = validator_text('validate.name_no_wildcards', 'The name must not contain the characters * ? [ ].');
    }
    if ($problems === [] && repo_mission_name_exists($db, $name, $excludeMissionId)) {
        $problems[] = validator_text('validate.name_taken', ':field already exists.', ['field' => $label]);
    }

    return $problems;
}

/**
 * Refuses a save over errors its caller already knows (a template prefix, the
 * rename lock) TOGETHER with everything the value validation finds, so the form
 * names all of them in one answer (NB-B). Reads only; without a known error it
 * does nothing and the caller's ordinary validation decides.
 *
 * @param array<string, string> $known field => message
 * @param array<string, mixed> $missionData
 */
function repo_refuse_mission_values(mysqli $db, array $missionData, array $known, int $excludeMissionId = 0, bool $requireName = false, bool $requireLocation = false): void
{
    if ($known === []) {
        return;
    }
    try {
        repo_validate_mission_values($db, $missionData, $excludeMissionId, $requireName, $requireLocation);
    } catch (ValidationException $exception) {
        foreach ($exception->errors() as $field => $message) {
            $known[$field] = isset($known[$field]) ? $known[$field] . ' ' . $message : $message;
        }
    }
    throw new ValidationException($known, (string) reset($known));
}
