<?php

declare(strict_types=1);

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/defaults.php';
require_once __DIR__ . '/inventory_field.php';
require_once __DIR__ . '/forms.php';
// vm_parse_interfaces() rejects an empty interface list with a field error.
require_once __DIR__ . '/validate.php';

/** Public compatibility facade for VM-editor form helpers. */
// N1e: the editor mode and the parts that depend on it.
require_once __DIR__ . '/vm_edit_mode.php';
require_once __DIR__ . '/vm_edit_values.php';
require_once __DIR__ . '/vm_edit_rows.php';
require_once __DIR__ . '/vm_edit_status.php';
// The editor's two live regions and the views behind them (VB2).
require_once __DIR__ . '/vm_edit_live.php';
require_once __DIR__ . '/vm_edit_names.php';
require_once __DIR__ . '/vm_edit_ram.php';
// QL-01/QL-03 B: the comparison after a POST that saved nothing.
require_once __DIR__ . '/vm_edit_conflict.php';
