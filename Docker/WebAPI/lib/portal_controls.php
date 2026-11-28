<?php

declare(strict_types=1);

require_once __DIR__ . '/lang.php';

/**
 * The shared operating patterns of the portal pages (R5, contract A72): filter
 * buttons, the empty value and the back link. Loaded by lib/layout_presenters.php,
 * so a caller that has the presenters has these. No page writes its own copy
 * (tests/Static/PortalSharedPatternContractTest.php).
 */

/**
 * The buttons of every list filter (R5/G25): "Filtern" as a secondary submit
 * and, where the filter has one, "Filter zurücksetzen" as a link styled as a
 * quiet button. Filtering re-reads a list and changes nothing, so it is never
 * the primary action of a page; the pages used to disagree on that (primary on
 * three, secondary on four) and showed the reset as a button on two and as a
 * bare text link on one. A filter of one select needs no reset: choosing the
 * first option is the reset.
 */
function portal_filter_buttons(string $applyLabel, ?string $resetUrl = null, string $resetLabel = ''): string
{
    $html = '<button class="button button-secondary" type="submit" data-filter-apply>' . h($applyLabel) . '</button>';
    if ($resetUrl !== null) {
        $html .= '<a class="button button-ghost" href="' . h($resetUrl) . '" data-filter-reset>' . h($resetLabel) . '</a>';
    }

    return $html;
}

/**
 * An empty value in a table cell or a fact row (R5/G28): a grey dash for the
 * eye and the words "nicht gesetzt" for a screen reader, which would otherwise
 * read nothing or "Geviertstrich". One form everywhere: the portal mixed a dash,
 * an empty cell, "Keine", "nicht gesetzt" and a badge plus dash in one table.
 * Words stay only where a form field offers "none" as a choice.
 */
function portal_empty_value(): string
{
    return '<span class="empty-value"><span aria-hidden="true">&mdash;</span><span class="sr-only">' . h(__t('common.not_set')) . '</span></span>';
}

/**
 * The way back from a sub-page to the page it was opened from (R5/G23).
 *
 * One form on every page: a secondary button, first in the page's first action
 * row. It used to come in four shapes (a button, a button naming its target, a
 * text link with a guillemet, a link in a paragraph), and a reader who had
 * learned one did not recognise the others. A page reached through the page
 * navigation (lib/mission_nav.php) has that navigation as its way back and
 * renders none of its own, which is why the VM list carries no back button.
 */
function portal_back_link(string $url, string $label): string
{
    return '<a class="button button-secondary" href="' . h($url) . '" data-back-link>' . h($label) . '</a>';
}
