<?php

declare(strict_types=1);

require_once __DIR__ . '/help_page.php';

/**
 * A help sentence whose quoted section names link to those sections (HT1).
 *
 * The catalog keeps the plain sentence with the name in quotes („…“ in German,
 * "…" in English); the name itself comes from the key of the heading it points
 * to, so a renamed heading fails here instead of leaving a quote that leads
 * nowhere. A null address keeps the name as plain text: the caller passes null
 * for a tab this reader may not open (help_panel_visible()).
 *
 * The result is escaped HTML. It sits beside lib/help_page.php because lib/help/
 * holds exactly the registered panel partials.
 *
 * @param array<string, ?string> $links heading key => address from help_url() or help_anchor_url()
 * @param array<string, string|int> $params
 */
function help_linked_text(string $key, array $links, array $params = []): string
{
    $text = __t($key, $params);
    $spans = [];
    foreach ($links as $labelKey => $url) {
        $label = __t($labelKey);
        $at = false;
        foreach (['„' . $label . '“', '"' . $label . '"'] as $quoted) {
            $found = strpos($text, $quoted);
            if ($found !== false) {
                $at = $found + (int) strpos($quoted, $label);
                break;
            }
        }
        if ($at === false) {
            throw new LogicException($key . ' does not quote the name of ' . $labelKey . '.');
        }
        if ($url !== null) {
            $spans[$at] = [$label, $url];
        }
    }
    ksort($spans);

    $html = '';
    $offset = 0;
    foreach ($spans as $at => [$label, $url]) {
        $html .= h(substr($text, $offset, $at - $offset)) . '<a href="' . h($url) . '">' . h($label) . '</a>';
        $offset = $at + strlen($label);
    }

    return $html . h(substr($text, $offset));
}
