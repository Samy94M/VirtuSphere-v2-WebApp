<?php

declare(strict_types=1);

require_once __DIR__ . '/lang.php';
// portal_empty_value() (R5/G28).
require_once __DIR__ . '/layout_presenters.php';

/**
 * Shared copy accelerator for portal values (F04, A44/R52).
 *
 * The value itself always remains visible/selectable. Static displays carry
 * their displayed value; form controls carry only the source element id so the
 * browser reads the current input value rather than a stale server snapshot.
 *
 * HK1 (11.12.2026): the button carries its three labels (idle, copied, failed)
 * stacked in one grid cell, so the confirmation appears inside the button
 * without changing its width or pushing the sentence around it. The status
 * line stays a live region for screen readers but is visually hidden.
 */

/**
 * Longest static value (in characters) that becomes part of the accessible
 * name (K11). Every help command and path, the job id and the host-key
 * commands fit; the stored autoimporter line, client log paths beyond this
 * length and the support copy keep the plain name.
 */
const PORTAL_COPY_NAMED_VALUE_MAX = 80;

function portal_copy_button(string $accessibleLabel, string $value = '', string $sourceId = ''): string
{
    if ($sourceId === '' && $value === '') {
        return '';
    }

    $attrs = $sourceId !== ''
        ? ' data-copy-source="' . h($sourceId) . '"'
        : ' data-copy-value="' . h($value) . '"';
    if ($sourceId !== '' && $value === '') {
        // Hidden is the safe server fallback for an empty source; JavaScript
        // re-evaluates it from the control's current value.
        $attrs .= ' hidden';
    }

    return '<button type="button" class="button button-ghost copy-button"'
        . $attrs
        . portal_copy_button_tail($accessibleLabel);
}

/**
 * Name, status texts, the three stacked labels and the status line shared by
 * every copy button. The accessible name is aria-label and never changes while
 * a label is shown; the labels are what a sighted reader sees.
 */
function portal_copy_button_tail(string $accessibleLabel): string
{
    return ' aria-label="' . h($accessibleLabel) . '"'
        . ' data-copy-done="' . h(__t('common.copy_done')) . '"'
        . ' data-copy-failed="' . h(__t('common.copy_failed')) . '">'
        . '<span class="copy-labels">'
        . '<span class="copy-label copy-label-idle">' . h(__t('common.copy')) . '</span>'
        . '<span class="copy-label copy-label-done">' . h(__t('common.copy_done')) . '</span>'
        . '<span class="copy-label copy-label-failed">' . h(__t('common.copy_failed_short')) . '</span>'
        . '</span></button>'
        . '<span class="copy-status sr-only" role="status" data-copy-status></span>';
}

/**
 * Accessible name of a static value's button (K11): the value is named when it
 * is a short single line, so several buttons in one paragraph differ.
 */
function portal_copy_value_label(string $value, string $label): string
{
    if (mb_strlen($value, 'UTF-8') > PORTAL_COPY_NAMED_VALUE_MAX
        || preg_match('/[\x00-\x1F\x7F]/u', $value) === 1) {
        return __t('common.copy_value', ['label' => $label]);
    }

    return __t('common.copy_value_named', ['label' => $label, 'value' => $value]);
}

/** A static value plus its copy accelerator; empty values get no action. */
function portal_copy_value(string $value, string $label, bool $code = false): string
{
    if ($value === '') {
        return portal_empty_value();
    }

    $tag = $code ? 'code' : 'span';

    return '<span class="copy-control"><' . $tag . ' class="copy-value">' . h($value) . '</' . $tag . '>'
        . portal_copy_button(portal_copy_value_label($value, $label), $value)
        . '</span>';
}

/**
 * Copy accelerator beside a form field. The input remains the value owner.
 */
function portal_copy_input_button(string $sourceId, string $currentValue, string $label): string
{
    return portal_copy_button(__t('common.copy_value', ['label' => $label]), $currentValue, $sourceId);
}

/** Browser resolves the local href against its actual origin; no Host header becomes copied data. */
function portal_copy_local_link(string $href, string $label): string
{
    if (preg_match('/\A[a-z_]+\.php\?[a-z0-9_=%&.-]+\z/D', $href) !== 1) {
        throw new InvalidArgumentException('Copy link must be a local portal URL.');
    }

    return '<span class="copy-control"><a class="copy-value" href="' . h($href) . '">' . h($label) . '</a>'
        . '<button type="button" class="button button-ghost copy-button" data-copy-link="' . h($href) . '"'
        . portal_copy_button_tail(__t('common.copy_value', ['label' => $label]))
        . '</span>';
}
