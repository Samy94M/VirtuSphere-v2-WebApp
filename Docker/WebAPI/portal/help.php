<?php

declare(strict_types=1);

require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/layout.php';
// The system-status help panel interpolates the ESXi traffic-light thresholds
// (ADR-0023); without this require the constants are undefined here and PHP
// fatals mid-render, truncating every panel after it. The same panel renders the
// cause table from connection_error_message(), the SSoT for that wording.
require_once __DIR__ . '/../lib/deploy_constants.php';
require_once __DIR__ . '/../lib/deploy_display.php';
require_once __DIR__ . '/../lib/vm_network_contract.php';
require_once __DIR__ . '/../lib/ansible_command_modes.php';
require_once __DIR__ . '/../lib/connection_errors.php';
// The same panel renders the three Ampel legends through the SSoT renderer the
// System status page itself uses, so neither side can list a state the other
// does not (system_status.php's legend used to omit `missing`).
require_once __DIR__ . '/../lib/system_status.php';
// The users panel quotes the configured password minimum, not a hardcoded one.
require_once __DIR__ . '/../lib/password_policy.php';
// The missions panel quotes how long an import preview stays valid; that bound
// lives next to the importer, not in constants.php.
require_once __DIR__ . '/../lib/mission_transfer.php';
require_once __DIR__ . '/../lib/help_page.php';
// HL2/H7: the head line of a printed tab.
require_once __DIR__ . '/../lib/help_print.php';
// AU8: commands and paths as code, and the texts of the search.
require_once __DIR__ . '/../lib/help_render.php';

/** @var mysqli $connection Provided by bootstrap.php. */
$user = portal_require_user($connection);

$helpTabs = help_tabs_for_user($user);
$canUsers = can('users.manage', $user);

layout_header(__t('help.title'), $user, 'help');
?>
<?php // AU8: data-help-page scopes help.css and help.js; data-tabs-findable lets
      // the browser's own find (Ctrl+F) search the hidden tabs and open the
      // one it found (hidden="until-found", core.js). ?>
<div class="stack help-page" data-tabs data-tabs-findable data-help-page>
    <?php // HL1/H8: an address whose section this reader cannot open (it does
          // not exist, or the role may not see it) is told here, one text for
          // both. A status, no alert; help.js fills it, so without script it
          // stays empty and takes no room. ?>
    <div class="help-missing" role="status" data-help-missing data-message="<?php echo h(__t('help.link_target_missing')); ?>"></div>
    <?php // The search reads the text of the panels below, which are exactly the
          // ones this reader may open; without script the field stays hidden
          // and every tab is shown in full. ?>
    <div class="panel help-search" role="search" data-help-search hidden>
        <?php // HL2/H10: "/" reaches the field (help.js); the key beside the
              // label is the only visible hint, the attribute tells it to
              // assistive technology. ?>
        <label for="help-search-input"><?php echo h(__t('help.search_label')); ?> <kbd class="help-search-key" aria-hidden="true">/</kbd></label>
        <input type="search" id="help-search-input" autocomplete="off" spellcheck="false" aria-keyshortcuts="/" placeholder="<?php echo h(__t('help.search_placeholder')); ?>" data-help-search-input>
        <p class="muted help-search-status" role="status" data-help-search-status></p>
        <div class="help-search-results" data-help-search-results hidden></div>
    </div>
    <script type="application/json" data-help-i18n nonce="<?php echo h(virtusphere_csp_nonce()); ?>"><?php echo json_encode(help_search_island(), JSON_HEX_TAG | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR); ?></script>

    <div class="tab-list" role="tablist" aria-label="<?php echo h(__t('help.tabs_label')); ?>" data-tab-list hidden>
        <?php foreach ($helpTabs as $tabKey => $tabLabel): ?>
            <button type="button" class="tab" id="tab-<?php echo h($tabKey); ?>" role="tab"
                    aria-controls="panel-<?php echo h($tabKey); ?>" aria-selected="false"
                    data-tab-target="panel-<?php echo h($tabKey); ?>"><?php echo h($tabLabel); ?></button>
        <?php endforeach; ?>
    </div>

    <div class="help-panels">
    <?php
    // Each panel renders into a buffer first: its table of contents is read
    // from the sections it actually rendered (help_panel_with_toc()), and its
    // commands and paths become code with a copy control (help_render_inline_code()).
    // HL2/H7: each panel opens with the head line of its printout, read once
    // for the page (help_print_head()).
    $printHead = help_print_head_values(time(), portal_release());
    foreach (VIRTUSPHERE_HELP_PANELS as $panel => $definition) {
        if (help_panel_visible($panel, $user)) {
            ob_start();
            require __DIR__ . '/../lib/help/' . $definition['partial'];
            $panelHtml = help_panel_with_toc(help_render_inline_code((string) ob_get_clean()), $panel);
            echo help_panel_with_print_head($panelHtml, $panel, help_print_head((string) ($helpTabs[$panel] ?? ''), $printHead));
        }
    }
    ?>
    </div>
</div>
<?php layout_footer(); ?>
