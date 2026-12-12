<?php

declare(strict_types=1);

const VIRTUSPHERE_HELP_PANELS = [
    'overview' => ['label' => 'help.tab_overview', 'permission' => '', 'partial' => 'overview.php'],
    'missions' => ['label' => 'help.tab_missions', 'permission' => '', 'partial' => 'missions.php'],
    'packages' => ['label' => 'help.tab_packages', 'permission' => '', 'partial' => 'packages.php'],
    'deploy' => ['label' => 'help.tab_deploy', 'permission' => 'deploy.run', 'partial' => 'deploy.php'],
    'system-status' => ['label' => 'help.tab_system_status', 'permission' => '', 'partial' => 'system_status.php'],
    'users' => ['label' => 'help.tab_users', 'permission' => '', 'partial' => 'users.php'],
    'credentials' => ['label' => 'help.tab_credentials', 'permission' => 'credentials.manage', 'partial' => 'credentials.php'],
    'settings' => ['label' => 'help.tab_settings', 'permission' => 'system.config', 'partial' => 'settings.php'],
    'stack' => ['label' => 'help.tab_stack', 'permission' => '', 'partial' => 'stack.php'],
];

const VIRTUSPHERE_HELP_SECTIONS = [
    'help-backup' => 'stack',
    'help-unsaved-changes' => 'overview',
    'help-copying-values' => 'overview',
    // The dashboard numbers and the overview they open: what is counted, when,
    // and why a list can differ from the tile it was opened from.
    'help-dashboard-counts' => 'overview',
    'help-effective-values' => 'missions',
    'help-work-context' => 'missions',
    // The path of a VM as a drawing: the derived phases in rank order. The
    // status section below it explains each phase and finding in words.
    'help-vm-path' => 'missions',
    // PR-R4A: the long field hints of the VM editor and the mission details
    // were cut to one or two sentences; their detail lives in these sections,
    // and each field links to the one that explains it.
    'help-vm-edit' => 'missions',
    'help-disk-types' => 'missions',
    'help-hotplug' => 'missions',
    'help-autostart' => 'deploy',
    'help-deploy-verbose' => 'deploy',
    'help-deploy-storage' => 'deploy',
    // The same for the settings and credentials pages (PR-R4A).
    'help-settings-machine-api' => 'settings',
    'help-settings-allowlist' => 'settings',
    'help-settings-token' => 'settings',
    'help-settings-retire' => 'settings',
    'help-settings-ansible-test' => 'settings',
    'help-settings-https' => 'settings',
    'help-settings-version' => 'settings',
    'help-credentials-trust' => 'credentials',
    'help-host-identity' => 'credentials',
    'help-credentials-tests' => 'credentials',
    'help-status-overview' => 'system-status',
    // The status vocabulary (SY2): every tone with its word, colour and icon.
    'help-status-vocabulary' => 'system-status',
    'help-status-deploy' => 'system-status',
    'help-status-directory' => 'system-status',
    'help-status-host' => 'system-status',
    'help-status-mecm' => 'system-status',
    // The per-cause steps of the device sync. A punctual run with open points
    // links here from its card instead of repeating the cause list there.
    'help-status-device-causes' => 'system-status',
    'help-status-esxi' => 'system-status',
    // The deploy service is explained ONCE, in the deploy help, although its
    // card lives on System status and its expectation sentence on the deploy
    // page. Two texts about one state machine drift; a link does not.
    'help-deploy-service' => 'deploy',
    // The queue blocker for an oversized job scope links here. Its own sentence
    // says what to do (split the selection) and carries the link that does it;
    // what it cannot carry is WHY there is a ceiling at all, and that answer
    // belongs in one place rather than in every blocker message.
    'help-network-contract' => 'deploy',
    // The per-VM create progress, and above all what an unresolved unit means.
    // The card on the job log states the fact and links here; it must not also
    // explain, because the explanation is four paragraphs long and would then
    // sit inside a card that a reader opens to count VMs.
    'help-create-progress' => 'deploy',
    'help-action-outcomes' => 'deploy',
    // Two drawings in the deploy help: the steps each mode runs (from
    // ansible_playbooks_for_mode()) and the states of a job (from the status
    // sets; the Mermaid twin is in docs/operations/deploy-flows.md).
    'help-deploy-modes' => 'deploy',
    'help-deploy-job-states' => 'deploy',
    // The APP_KEY error texts of the directory page link here (R11). The
    // rotation steps themselves live in the operations document.
    'help-app-key' => 'stack',
    // How to read the audit log text column: the stored sentences are English
    // with technical codes, and nothing rewrites them.
    'help-log-texts' => 'system-status',
    // The port group catalog and why it is read-only. PR-R6 moved it from the
    // System status panel to the catalog panel, next to packages and operating
    // systems: it is the third catalog an operator picks from.
    'help-vlans' => 'packages',
    // AU8: reading a package report. The report list and a single report link
    // here; the section heading is the catalog panel's diagnostics subheading.
    'help-package-reports' => 'packages',
    // PR-R6: every H2 section carries an anchor, because the generated table
    // of contents (help_panel_with_toc()) links each one. These sections had
    // no anchor before; their content did not change.
    'help-intro' => 'overview',
    'help-workflow' => 'overview',
    'help-glossary' => 'overview',
    'help-missions' => 'missions',
    'help-mission-transfer' => 'missions',
    'help-creator' => 'missions',
    'help-naming' => 'missions',
    'help-rollout' => 'missions',
    // AW4: the MECM name check before the deployment. The finding at the VM and
    // the queue warning on the deploy page both link here.
    'help-mecm-name-check' => 'missions',
    'help-location' => 'missions',
    'help-bulk' => 'missions',
    'help-vm-status' => 'missions',
    'help-badges' => 'missions',
    'help-vm-retire' => 'missions',
    'help-packages' => 'packages',
    'help-os' => 'packages',
    'help-deploy-requirements' => 'deploy',
    'help-deploy-warnings' => 'deploy',
    'help-deploy-mode-list' => 'deploy',
    'help-deploy-schedule' => 'deploy',
    'help-deploy-result' => 'deploy',
    'help-deploy-log' => 'deploy',
    'help-deploy-cancel' => 'deploy',
    'help-deploy-retry' => 'deploy',
    'help-status-first-aid' => 'system-status',
    'help-status-reading' => 'system-status',
    'help-status-client-phases' => 'system-status',
    'help-status-credential-tests' => 'system-status',
    'help-logs' => 'system-status',
    'help-roles' => 'users',
    'help-users' => 'users',
    'help-user-create' => 'users',
    'help-user-actions' => 'users',
    'help-user-safety' => 'users',
    'help-directory' => 'users',
    'help-directory-troubleshooting' => 'users',
    'help-credentials-kinds' => 'credentials',
    'help-settings-intro' => 'settings',
    'help-settings-deploy' => 'settings',
    'help-settings-catalog' => 'settings',
    'help-settings-system' => 'settings',
    'help-stack-faq' => 'stack',
    'help-operations' => 'stack',
    // A new section: the internal terms that stood in the overview glossary.
    'help-internal-terms' => 'stack',
];

function help_panel_visible(string $panel, array $user): bool
{
    if (!array_key_exists($panel, VIRTUSPHERE_HELP_PANELS)) {
        return false;
    }
    $permission = VIRTUSPHERE_HELP_PANELS[$panel]['permission'];

    return $permission === '' || can($permission, $user);
}

/** @return array<string,string> */
function help_tabs_for_user(array $user): array
{
    $tabs = [];
    foreach (VIRTUSPHERE_HELP_PANELS as $panel => $definition) {
        if (help_panel_visible($panel, $user)) {
            $tabs[$panel] = __t($definition['label']);
        }
    }

    return $tabs;
}

function help_url(string $panel, ?string $section = null): string
{
    if (!array_key_exists($panel, VIRTUSPHERE_HELP_PANELS)) {
        throw new InvalidArgumentException('Unknown help panel.');
    }
    if ($section === null) {
        return 'help.php#panel-' . $panel;
    }
    if ((VIRTUSPHERE_HELP_SECTIONS[$section] ?? null) !== $panel) {
        throw new InvalidArgumentException('Unknown help section for panel.');
    }

    return 'help.php#' . $section;
}

/**
 * AU8: the jump mark of a subheading or FAQ question, derived from its catalog
 * key instead of written by hand. The module prefix "help_" and the suffix
 * "_heading" drop, and a key that repeats its module name loses the repetition;
 * a double hyphen separates module and key:
 * help_system_status.system_status_roles_heading becomes help-system-status--roles,
 * help_stack.stack_q4 becomes help-stack--q4. The double hyphen keeps every
 * derived mark apart from the registered sections, which keep their written
 * single-hyphen ids because portal pages link to them through help_url()
 * (help_settings.settings_https_heading would otherwise have derived the id of
 * the section around it). help_subheading() in lib/help_render.php renders it.
 * A rename of the key moves the mark; HelpJumpTargetContractTest keeps every
 * derived mark unique and apart from the registry.
 */
function help_heading_anchor(string $key): string
{
    $parts = explode('.', $key, 2);
    if (count($parts) !== 2 || preg_match('~\A[a-z][a-z0-9_]*\z~', $parts[0]) !== 1 || preg_match('~\A[a-z0-9_]+\z~', $parts[1]) !== 1) {
        throw new InvalidArgumentException('Help heading key must be module.key.');
    }
    $module = (string) preg_replace('~\Ahelp_~', '', $parts[0]);
    $name = (string) preg_replace('~_heading\z~', '', $parts[1]);
    if (str_starts_with($name, $module . '_')) {
        $name = substr($name, strlen($module) + 1);
    }

    return 'help-' . str_replace('_', '-', $module) . '--' . str_replace('_', '-', $name);
}

/**
 * The address of a mark read back from rendered help markup (the table of
 * contents, AU8). A derived subheading mark is no help_url() section: portal
 * pages link only to registered sections, so this builder serves the help page
 * itself and refuses anything that is not a help mark.
 */
function help_anchor_url(string $id): string
{
    if (preg_match('~\Ahelp-[a-z0-9-]+\z~', $id) !== 1) {
        throw new InvalidArgumentException('Not a help anchor.');
    }

    return 'help.php#' . $id;
}

/**
 * One top-level help section: a <section class="panel…"> whose first element is
 * its <h2>, with the section's anchor on either of the two. The table of
 * contents reads the rendered panel with this pattern and HelpTableOfContentsTest
 * reads the partial sources with it, so a section the contents would miss fails
 * the test instead of silently dropping out of the list (PR-R6).
 */
const VIRTUSPHERE_HELP_TOC_SECTION_PATTERN = '~<section\b([^>]*\bclass="panel\b[^"]*"[^>]*)>\s*<h2\b([^>]*)>(.*?)</h2>~s';

/**
 * The top-level sections of one rendered help panel, in page order, read from
 * the markup the partial actually produced (never from a written list, which
 * would go stale the first time a section moves).
 *
 * Each section also lists its subheadings (H3) that carry a mark, in page
 * order: since AU8 every subheading of a partial has one (help_subheading()).
 *
 * @return list<array{id: string, label: string, children: list<array{id: string, label: string}>}>
 */
function help_panel_sections(string $html): array
{
    preg_match_all(VIRTUSPHERE_HELP_TOC_SECTION_PATTERN, $html, $matches, PREG_SET_ORDER | PREG_OFFSET_CAPTURE);
    $sections = [];
    foreach ($matches as $index => $match) {
        $id = null;
        foreach ([$match[1][0], $match[2][0]] as $attributes) {
            if (preg_match('~\sid="(help-[a-z-]+)"~', $attributes, $idMatch) === 1) {
                $id = $idMatch[1];
                break;
            }
        }
        if ($id === null) {
            continue;
        }
        // The subheadings between this section's H2 and the next section.
        $from = $match[0][1] + strlen($match[0][0]);
        $to = isset($matches[$index + 1]) ? $matches[$index + 1][0][1] : strlen($html);
        preg_match_all('~<h3\b[^>]*\sid="(help-[a-z0-9-]+)"[^>]*>(.*?)</h3>~s', substr($html, $from, $to - $from), $subMatches, PREG_SET_ORDER);
        $children = [];
        foreach ($subMatches as $sub) {
            $children[] = ['id' => $sub[1], 'label' => trim(strip_tags($sub[2]))];
        }
        // The heading was escaped when the partial rendered it; only markup
        // inside it (none today) is dropped, the escaped text stays escaped.
        $sections[] = ['id' => $id, 'label' => trim(strip_tags($match[3][0])), 'children' => $children];
    }

    return $sections;
}

/**
 * A rendered help panel with its table of contents placed directly after the
 * panel's opening tag: one link per top-level section, in page order, each
 * with its marked subheadings as a nested list. A panel with fewer than two
 * sections gets none (a list of one entry says nothing).
 *
 * AU8: the contents and the sections sit in one layout box, so a wide screen
 * shows the contents as a column beside the text that stays in view while
 * the reader scrolls (help.css); a narrow screen keeps it above the text.
 *
 * HL1: the column opens with a head of skip link into the text of the tab
 * (H9), heading, the way back to the top of the tab and, for script, the print
 * button (help.js shows it). On a wide screen the head stays at the top while
 * the column scrolls in itself (H2); a narrow screen still shows the actions
 * after the list (help.css). Each entry carries its label once more in data-label:
 * help.css stacks a bold copy of it under the visible text, so the entry is as
 * tall as its bold form and nothing moves when the mark of the current entry
 * (bold, edge mark) wanders (H12).
 */
function help_panel_with_toc(string $html, string $panel): string
{
    $sections = help_panel_sections($html);
    if (count($sections) < 2) {
        return $html;
    }
    $titleId = 'toc-' . $panel;
    $bodyId = 'text-' . $panel;
    // The labels are escaped text already (help_panel_sections()), so they can
    // stand in the attribute as they are.
    $entry = static fn (string $href, string $label): string => '<a href="' . h($href) . '" data-label="' . $label . '"><span>' . $label . '</span></a>';
    $items = '';
    foreach ($sections as $section) {
        $children = '';
        foreach ($section['children'] as $child) {
            $children .= '<li>' . $entry(help_anchor_url($child['id']), $child['label']) . '</li>';
        }
        $items .= '<li>' . $entry(help_url($panel, $section['id']), $section['label'])
            . ($children === '' ? '' : '<ol>' . $children . '</ol>') . '</li>';
    }
    $nav = '<nav class="panel help-toc" aria-labelledby="' . h($titleId) . '" data-help-toc>'
        . '<div class="help-toc-head">'
        . '<a class="help-toc-skip" href="#' . h($bodyId) . '" data-help-toc-skip>' . h(__t('help.toc_skip')) . '</a>'
        . '<h2 id="' . h($titleId) . '">' . h(__t('help.toc_label')) . '</h2>'
        . '<p class="help-toc-actions"><a href="' . h(help_url($panel)) . '">' . h(__t('help.toc_top')) . '</a>'
        . ' <button type="button" class="button button-ghost" data-help-print hidden>' . h(__t('help.toc_print')) . '</button></p>'
        . '</div>'
        . '<ol>' . $items . '</ol>'
        . '</nav>';

    $opening = '~<div\b[^>]*\bid="panel-' . preg_quote($panel, '~') . '"[^>]*>~';
    if (preg_match($opening, $html, $match, PREG_OFFSET_CAPTURE) !== 1) {
        return $html;
    }
    $at = $match[0][1] + strlen($match[0][0]);
    $closing = strrpos($html, '</div>');
    if ($closing === false || $closing < $at) {
        return $html;
    }

    return substr($html, 0, $at)
        . "\n        " . '<div class="help-panel-layout">' . $nav . '<div class="stack help-panel-body" id="' . h($bodyId) . '" tabindex="-1">'
        . substr($html, $at, $closing - $at)
        . '</div></div>' . "\n    "
        . substr($html, $closing);
}

/**
 * Stack FAQ questions whose answer list is a numbered sequence (<ol>). The kind
 * of list is the one thing the catalog keys cannot say; everything else comes
 * from the catalog through help_stack_faq().
 */
const VIRTUSPHERE_HELP_STACK_FAQ_ORDERED_LISTS = [4];

/**
 * The stack FAQ as catalog keys, read from the catalog instead of a written
 * table of counts (W3D, N1D): a written count leaves a new key unrendered and
 * nothing notices. Question n exists while help_stack.stack_q<n> does. Its answer
 * is every paragraph stack_a<n>_p1..m and, when stack_a<n>_li1 exists, one list
 * stack_a<n>_li1..k after the first paragraph; the paragraph numbers run on
 * after the list. HelpStackFaqTest proves that this shape renders every
 * stack_q/stack_a key of both catalogs and nothing else.
 *
 * @param callable(string): int $countNumbered Lang::countNumbered() for one locale
 * @return list<array{question: string, before: list<string>, list_tag: 'ol'|'ul'|null, items: list<string>, after: list<string>}>
 */
function help_stack_faq(callable $countNumbered): array
{
    $numbered = static function (string $prefix) use ($countNumbered): array {
        $keys = [];
        $count = $countNumbered($prefix);
        for ($i = 1; $i <= $count; $i++) {
            $keys[] = $prefix . $i;
        }

        return $keys;
    };

    $faq = [];
    foreach ($numbered('help_stack.stack_q') as $index => $question) {
        $answer = 'help_stack.stack_a' . ($index + 1);
        $paragraphs = $numbered($answer . '_p');
        $items = $numbered($answer . '_li');
        $split = $items === [] ? count($paragraphs) : min(1, count($paragraphs));
        $listTag = null;
        if ($items !== []) {
            $listTag = in_array($index + 1, VIRTUSPHERE_HELP_STACK_FAQ_ORDERED_LISTS, true) ? 'ol' : 'ul';
        }
        $faq[] = [
            'question' => $question,
            'before' => array_slice($paragraphs, 0, $split),
            'list_tag' => $listTag,
            'items' => $items,
            'after' => array_slice($paragraphs, $split),
        ];
    }

    return $faq;
}
