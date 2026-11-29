<?php

declare(strict_types=1);

// form_state(), form_remember() and the id contract of every control.
require_once __DIR__ . '/forms.php';
require_once __DIR__ . '/validate.php';

/**
 * The error summary above a form (R5/G32, NB-B): it names EVERY field error of a
 * refused save, each linked to its control. A message that is not a field error
 * (a conflict, a refused write) stands as its own line.
 *
 * @param array<string, string> $errors field => message
 * @param array<string, string> $controls field => id of its control; a field
 *        without a control on the form is listed without a link
 */
function form_error_summary_html(string $message, array $errors, array $controls): string
{
    if ($message === '' && $errors === []) {
        return '';
    }
    $html = '<div class="alert alert-error" role="alert">';
    if ($errors === []) {
        return $html . h($message) . '</div>';
    }
    $count = count($errors);
    $html .= '<p>' . h(__t($count === 1 ? 'common.form_errors_one' : 'common.form_errors_many', ['count' => $count])) . '</p>';
    if ($message !== '' && !in_array($message, $errors, true)) {
        $html .= '<p>' . h($message) . '</p>';
    }
    $html .= '<ul>';
    foreach ($errors as $field => $text) {
        $html .= isset($controls[$field])
            ? '<li><a href="#' . h($controls[$field]) . '">' . h($text) . '</a></li>'
            : '<li>' . h($text) . '</li>';
    }

    return $html . '</ul></div>';
}

/**
 * Remembers a refused save of a page that answers with a redirect: the values,
 * the field errors and the summary the next render shows instead of a flash
 * that could name one error only. Nothing was written when this is called.
 *
 * @param array<string, mixed> $old
 */
function form_remember_refusal(string $form, array $old, ValidationException $exception): void
{
    form_remember($form, $old, $exception->errors());
    $message = $exception->getMessage();
    // An exception built from field errors alone carries the generic sentence,
    // which says nothing beside the list.
    if ($exception->errors() !== [] && $message === validator_text('validate.failed', 'Validation failed.')) {
        $message = '';
    }
    $_SESSION['_form_state'][$form]['summary'] = $message;
}

/**
 * The remembered summary of a form, '' when its last save was not refused over
 * its fields.
 *
 * @param list<string> $fields the controls of the form, ids from form_element_id()
 */
function form_remembered_summary_html(string $form, array $fields): string
{
    $state = form_state()[$form] ?? null;
    if (!is_array($state) || !is_string($state['summary'] ?? null)) {
        return '';
    }
    $errors = [];
    foreach (is_array($state['errors'] ?? null) ? $state['errors'] : [] as $field => $message) {
        $errors[(string) $field] = (string) $message;
    }
    $controls = [];
    foreach ($fields as $field) {
        $controls[$field] = form_element_id($form, $field);
    }

    return form_error_summary_html($state['summary'], $errors, $controls);
}
