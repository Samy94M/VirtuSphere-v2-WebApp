<?php

declare(strict_types=1);

// AU8: what help.php does to a rendered help panel besides its table of
// contents, and the data its search reads. Required by portal/help.php only.
require_once __DIR__ . '/copy_control.php';
require_once __DIR__ . '/help_page.php';

/**
 * A help subheading with its jump mark derived from the catalog key
 * (help_heading_anchor(), AU8). tabindex="-1" lets the jump move the focus
 * there, as on the registered headings. $tag is h3 or h4.
 *
 * @param array<string, string|int> $params
 */
function help_subheading(string $key, string $tag = 'h3', array $params = []): string
{
    if ($tag !== 'h3' && $tag !== 'h4') {
        throw new InvalidArgumentException('Help subheadings are h3 or h4.');
    }

    return '<' . $tag . ' id="' . h(help_heading_anchor($key)) . '" tabindex="-1">' . h(__t($key, $params)) . '</' . $tag . '>';
}

/**
 * A help paragraph that warns about a step that loses data or cannot be undone
 * outside the portal, in the portal's warning box (AU8). The sentence itself
 * says what is at stake; the box adds no "Achtung:" word (R15, block A).
 *
 * @param array<string, string|int> $params
 */
function help_warning(string $key, array $params = []): string
{
    return '<div class="alert alert-warning help-note" role="note"><p>' . h(__t($key, $params)) . '</p></div>';
}

/**
 * A command the help names for a host shell: quoted as „sudo sh scripts/backup.sh“
 * in the German catalog and "docker compose ps" in the English one, or a
 * PowerShell script written with its switches (install-VirtuSphere-MECM.ps1
 * -Upgrade -ServerOnly). Only these openings count, so a quoted portal word
 * („Abgeschlossen“) never turns into code, and a script named without switches
 * stays text. The quotes go; the code element marks the command instead. The
 * branch reset (?|…) keeps the command in group 1 for every alternative.
 */
const VIRTUSPHERE_HELP_COMMAND_PATTERN = '~(?|„((?:sudo |sh |curl |docker compose (?=\S))[^“\n]*)“|"((?:sudo |sh |curl |docker compose (?=\S))[^"\n]*)"|(?<![\w.-])([A-Za-z][\w-]*\.ps1(?: -[A-Za-z]+)+))~u';

/**
 * A path the help names: absolute host paths under the usual roots (/tmp alone
 * is one too), project paths from the repository root, Windows paths through an
 * environment variable and from a drive letter. A closing slash belongs to the
 * path (Docker/backups/); a sentence's full stop does not (help_render_paths()).
 */
const VIRTUSPHERE_HELP_PATH_PATTERN = '~(?<![\w/.%-])(?:/(?:(?:etc|var|opt|srv|usr|home)(?:/[\w.-]+)+|tmp(?![\w-])(?:/[\w.-]+)*)/?|(?:docs|scripts|Docker|Ansible|Powershell-MECM|lib)(?:/[\w.-]+)+/?|%[A-Za-z]+%(?:\\\\[\w.-]+)+|[A-Z]:\\\\(?:Program Files|[\w.-]+)(?:\\\\[\w.-]+)*)~u';

/**
 * A value that names a part to fill in or leaves the rest out ("…", <address>)
 * is not a command a reader can run as shown: code without a copy button (K3).
 */
function help_value_is_incomplete(string $value): bool
{
    return str_contains($value, '…') || str_contains($value, '...') || preg_match('~<[^<>\s]+>~u', $value) === 1;
}

/**
 * The documents of the project folder (docs/…) are not reachable in the portal,
 * so a copy button would only copy a name the reader cannot open here (K6). The
 * rule is the folder, never a list of file names.
 */
function help_path_is_document(string $path): bool
{
    return preg_match('~\Adocs(?:/|\z)~', $path) === 1;
}

/** A value of the help as code, with the shared copy control only where copying helps. */
function help_render_code(string $value, string $label, bool $copyable): string
{
    return $copyable
        ? portal_copy_value($value, $label, true)
        : '<code class="help-code">' . h($value) . '</code>';
}

/** Elements whose text stays as written: code already, links, headings, figures, controls. */
const VIRTUSPHERE_HELP_PLAIN_TEXT_ELEMENTS = ['a', 'button', 'code', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'script', 'style', 'summary', 'svg', 'textarea', 'title'];

/**
 * Commands and paths in the text of one rendered help panel become code with
 * the shared copy control (portal_copy_value(), R5/G34). The catalog keeps
 * plain sentences; the rendering finds the command by its quote and opening
 * word and the path by its root, so a new sentence with a command gets the
 * control without a markup convention in the catalog. Text inside links,
 * headings, existing code and the figures is left alone.
 */
function help_render_inline_code(string $html): string
{
    $parts = preg_split('~(<[^>]+>)~', $html, -1, PREG_SPLIT_DELIM_CAPTURE);
    if ($parts === false) {
        return $html;
    }
    $depth = 0;
    $out = '';
    foreach ($parts as $part) {
        if ($part !== '' && $part[0] === '<') {
            if (preg_match('~\A<(/?)([a-zA-Z][a-zA-Z0-9]*)\b[^>]*?(/?)>\z~', $part, $tag) === 1
                && in_array(strtolower($tag[2]), VIRTUSPHERE_HELP_PLAIN_TEXT_ELEMENTS, true)
                && $tag[3] !== '/'
            ) {
                $depth += $tag[1] === '/' ? -1 : 1;
                $depth = max(0, $depth);
            }
            $out .= $part;
            continue;
        }
        $out .= $depth > 0 ? $part : help_render_text_segment($part);
    }

    return $out;
}

/** One escaped text segment: unchanged unless it holds a command or a path. */
function help_render_text_segment(string $escaped): string
{
    $text = html_entity_decode($escaped, ENT_QUOTES | ENT_HTML5, 'UTF-8');
    if (preg_match(VIRTUSPHERE_HELP_COMMAND_PATTERN, $text) !== 1 && preg_match(VIRTUSPHERE_HELP_PATH_PATTERN, $text) !== 1) {
        return $escaped;
    }
    $out = '';
    $offset = 0;
    preg_match_all(VIRTUSPHERE_HELP_COMMAND_PATTERN, $text, $commands, PREG_SET_ORDER | PREG_OFFSET_CAPTURE);
    foreach ($commands as $command) {
        $out .= help_render_paths(substr($text, $offset, $command[0][1] - $offset));
        // Group 1 holds the command in both quote styles (branch reset); the
        // static analysis cannot see that, hence the fallback.
        $value = trim($command[1][0] ?? '');
        $out .= help_render_code($value, __t('common.command'), !help_value_is_incomplete($value));
        $offset = $command[0][1] + strlen($command[0][0]);
    }

    return $out . help_render_paths(substr($text, $offset));
}

/** Plain text with its paths as code; everything else escaped. */
function help_render_paths(string $text): string
{
    $out = '';
    $offset = 0;
    preg_match_all(VIRTUSPHERE_HELP_PATH_PATTERN, $text, $paths, PREG_OFFSET_CAPTURE);
    foreach ($paths[0] as [$path, $at]) {
        $trimmed = rtrim($path, '.');
        $out .= h(substr($text, $offset, $at - $offset));
        $out .= help_render_code($trimmed, __t('help.code_path'), !help_path_is_document($trimmed));
        $offset = $at + strlen($trimmed);
    }

    return $out . h(substr($text, $offset));
}

/**
 * The texts and search words the help script reads (ADR-0014: no translatable
 * string lives in JavaScript). The synonyms are search words, never shown:
 * a reader may type the word of another tool ("Job", "VLAN", "Log") for the
 * portal's word ("Auftrag", "Portgruppe", "Protokoll", R15).
 *
 * @return array<string, mixed>
 */
function help_search_island(): array
{
    $groups = [];
    foreach (explode(';', __t('help.search_synonyms')) as $group) {
        $words = array_values(array_filter(array_map('trim', explode(',', $group)), static fn (string $word): bool => $word !== ''));
        if (count($words) > 1) {
            $groups[] = $words;
        }
    }

    return [
        'results_one' => __t('help.search_results_one'),
        'results_many' => __t('help.search_results_many'),
        'none' => __t('help.search_none'),
        // HL2: the limit holds per tab (H6), the controls at an open hit (H5).
        'all' => __t('help.search_all'),
        'back' => __t('help.search_back'),
        'next' => __t('help.search_next'),
        'synonyms' => $groups,
    ];
}
