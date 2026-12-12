<?php

declare(strict_types=1);

// HL2/H7: the head line of a printed help tab (help.php puts it first into every
// rendered panel; help.css shows it only in print). Apart from help_page.php,
// which owns the panels, their contents and the section registry (ADR-0006
// size budget). The head names the release from the source the Version tab in
// Settings reads.
require_once __DIR__ . '/release_version.php';

/**
 * HL2/H7: what the head line of a printed tab says besides the tab: the date
 * and time the page was loaded, in the display language and portal time zone
 * (portal_format_epoch(), the one owner of that format), and the release from
 * the source the Version tab in Settings reads (portal_release()), or the text
 * that tab shows when there is no valid release number.
 *
 * @return array{date: string, version: string}
 */
function help_print_head_values(int $now, ?string $release): array
{
    return [
        'date' => portal_format_epoch($now),
        'version' => $release !== null
            ? __t('help.toc_print_version', ['version' => $release])
            : __t('settings.version_portal_invalid'),
    ];
}

/**
 * HL2/H7: the head line a printed tab begins with: "VirtuSphere Hilfe", the
 * tab, date and version (help_print_head_values()). help.css hides it on screen
 * (display: none, so no screen reader reads it either) and shows it in print;
 * aria-hidden keeps it out of the accessibility tree even where a style is
 * missing.
 *
 * @param array{date: string, version: string} $values
 */
function help_print_head(string $tabLabel, array $values): string
{
    return '<div class="help-print-head" aria-hidden="true" data-help-print-head>'
        . '<p><strong data-help-print-title>' . h(__t('help.toc_print_head')) . '</strong>'
        . ' <span data-help-print-tab>' . h($tabLabel) . '</span></p>'
        . '<p><span data-help-print-date>' . h($values['date']) . '</span>'
        . ' <span data-help-print-version>' . h($values['version']) . '</span></p>'
        . '</div>';
}

/**
 * HL2/H7: puts the print head first into the rendered panel, before the
 * contents and the text (help_panel_with_toc() has already run).
 */
function help_panel_with_print_head(string $html, string $panel, string $head): string
{
    $opening = '~<div\b[^>]*\bid="panel-' . preg_quote($panel, '~') . '"[^>]*>~';
    if (preg_match($opening, $html, $match, PREG_OFFSET_CAPTURE) !== 1) {
        return $html;
    }
    $at = $match[0][1] + strlen($match[0][0]);

    return substr($html, 0, $at) . "\n        " . $head . substr($html, $at);
}
