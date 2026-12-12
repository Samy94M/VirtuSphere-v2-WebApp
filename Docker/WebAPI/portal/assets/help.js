// Help page (AU8): search over every rendered tab (umlauts folded, a limit per
// tab, keyboard and the "/" key: HL2), the hit marked where the jump lands
// with the way back to the list and to the next hit (HL2), the table of contents that follows the reader (its list kept on
// the current entry, HL1), the sticky offsets, the notice for a missing jump
// target (HL1) and the print button. Loaded on help.php only
// (layout_script_registry()).
// The texts come from the [data-help-i18n] JSON island (ADR-0014); the tab
// panels hold only what this reader may open, so the search cannot find text
// of a tab the reader has no permission for. core.js owns the tabs and the
// jump itself; this file never re-implements either.
(function () {
    'use strict';

    var root = document.querySelector('[data-help-page]');
    if (!root) {
        return;
    }

    var i18n = {};
    var island = document.querySelector('[data-help-i18n]');
    if (island) {
        try {
            i18n = JSON.parse(island.textContent || '{}') || {};
        } catch (error) {
            i18n = {};
        }
    }

    // HL2/H6: the limit holds per tab, so every tab with a hit is listed.
    var PER_TAB = 10;
    var BLOCKS = 'p, li, td, th, dt, dd, summary, figcaption, h2, h3, h4';
    var ANCHORS = 'h2[id], h3[id], h4[id], details[id], section[id]';
    var panels = Array.prototype.slice.call(root.querySelectorAll('[data-tab-panel]'));

    // The catalog texts carry their placeholder (':count', ':query'); the
    // script fills exactly the one it names.
    function fill(template, placeholder, value) {
        return String(template || '').split(placeholder).join(String(value));
    }

    function normalize(text) {
        return String(text || '').replace(/\s+/g, ' ').trim();
    }

    // HL2/H10: the search compares a folded form, lower case with ä, ö, ü and ß
    // written as ae, oe, ue and ss, in the query and in the text alike, so
    // "schluessel" finds "Schlüssel". Plain ASCII folds to itself, so an English
    // search is unchanged. map[i] is the position in the original text of the
    // i-th folded character (and map[length] the end), so a mark found in the
    // folded form covers the original word, never half a letter.
    var FOLD = {'ä': 'ae', 'ö': 'oe', 'ü': 'ue', 'ß': 'ss'};

    function fold(text) {
        var source = String(text);
        var folded = '';
        var map = [];
        for (var i = 0; i < source.length; i++) {
            var low = source.charAt(i).toLocaleLowerCase();
            var part = Object.prototype.hasOwnProperty.call(FOLD, low) ? FOLD[low] : low;
            for (var k = 0; k < part.length; k++) {
                folded += part.charAt(k);
                map.push(i);
            }
        }
        map.push(source.length);
        return {text: folded, map: map};
    }

    // The first of the words (in their order: longest first) found in the
    // folded text from the folded position `from`, as a folded range.
    function nextWord(folded, words, from) {
        var best = null;
        words.forEach(function (word) {
            var at = folded.indexOf(word, from);
            if (at !== -1 && (best === null || at < best.at || (at === best.at && word.length > best.length))) {
                best = {at: at, length: word.length};
            }
        });
        return best;
    }

    // A folded range as a range of the original text (whole letters).
    function originalRange(folding, at, length) {
        return {start: folding.map[at], end: folding.map[at + length - 1] + 1};
    }

    // --- Sticky offsets -----------------------------------------------------
    // The topbar and the tab row stay in view; a jump target, the contents
    // column and the scroll spy all need their height, which depends on how
    // many rows the tab labels wrap into at this width.
    var topbar = document.querySelector('.topbar');
    var tabList = root.querySelector('[data-tab-list]');

    function stickyOffset() {
        var top = 0;
        if (topbar && getComputedStyle(topbar).position === 'sticky') {
            top = topbar.getBoundingClientRect().height;
        }
        var tabs = 0;
        if (tabList && !tabList.hidden && getComputedStyle(tabList).position === 'sticky') {
            tabs = tabList.getBoundingClientRect().height;
        }
        return {topbar: top, total: top + tabs};
    }

    function updateOffsets() {
        var offset = stickyOffset();
        root.style.setProperty('--help-topbar', Math.round(offset.topbar) + 'px');
        root.style.setProperty('--help-sticky', Math.round(offset.total) + 'px');
    }

    updateOffsets();
    window.addEventListener('resize', updateOffsets);
    if (window.ResizeObserver && tabList) {
        new ResizeObserver(updateOffsets).observe(tabList);
    }

    // --- Details on a jump ----------------------------------------------------
    // An FAQ answer sits in a closed <details>; a jump or a search hit inside it
    // must open it, or the reader lands on a closed question.
    function openDetails(element) {
        var node = element;
        while (node && node !== root) {
            if (node.tagName === 'DETAILS' && !node.open) {
                node.open = true;
            }
            node = node.parentElement;
        }
    }

    function openHashDetails() {
        var id = '';
        try {
            id = decodeURIComponent(window.location.hash.replace(/^#/, ''));
        } catch (error) {
            id = '';
        }
        var target = id ? document.getElementById(id) : null;
        if (target && root.contains(target)) {
            openDetails(target);
        }
    }

    openHashDetails();
    window.addEventListener('hashchange', openHashDetails);

    // --- Missing jump target (HL1/H8) ----------------------------------------
    // An address whose target is not on this page (a section that does not
    // exist, or one of a tab this role may not open: help.php renders only the
    // tabs the reader may open) used to open "Overview" without a word. It
    // still does, and the status above the help says why, in one text for both
    // cases so the page does not tell which sections other roles see. The next
    // jump or tab switch takes it away.
    var missing = root.querySelector('[data-help-missing]');

    function hashTargetMissing() {
        var raw = window.location.hash.replace(/^#/, '');
        if (raw === '') {
            return false;
        }
        var id = '';
        try {
            id = decodeURIComponent(raw);
        } catch (error) {
            return true;
        }
        return id === '' || document.getElementById(id) === null;
    }

    function clearMissing() {
        if (missing) {
            missing.textContent = '';
        }
    }

    function updateMissing(bringIntoView) {
        if (!missing) {
            return;
        }
        clearMissing();
        if (!hashTargetMissing()) {
            return;
        }
        var note = document.createElement('p');
        note.className = 'alert alert-info';
        note.textContent = missing.getAttribute('data-message') || '';
        missing.appendChild(note);
        // A jump from deep inside a tab: bring the notice out from under the
        // sticky topbar (nothing else moves the page for a missing target).
        var top = note.getBoundingClientRect().top;
        var covered = stickyOffset().topbar;
        if (bringIntoView && top < covered) {
            window.scrollTo(0, Math.max(0, window.scrollY + top - covered - 12));
        }
    }

    updateMissing(false);
    window.addEventListener('hashchange', function () {
        updateMissing(true);
    });
    if (tabList) {
        tabList.addEventListener('click', function (event) {
            if (event.target.closest('[data-tab-target]')) {
                clearMissing();
            }
        });
        tabList.addEventListener('keydown', function (event) {
            if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].indexOf(event.key) !== -1) {
                clearMissing();
            }
        });
    }

    // --- Index ----------------------------------------------------------------
    function tabLabel(panel) {
        var tab = root.querySelector('[data-tab-target="' + panel.id + '"]');
        return tab ? normalize(tab.textContent) : '';
    }

    function anchorTitle(anchor) {
        if (anchor.tagName === 'SECTION') {
            var heading = anchor.querySelector('h2');
            return heading ? normalize(heading.textContent) : '';
        }
        if (anchor.tagName === 'DETAILS') {
            var summary = anchor.querySelector('summary');
            return summary ? normalize(summary.textContent) : '';
        }
        return normalize(anchor.textContent);
    }

    var index = null;

    // The words of a copy control ("Kopieren") and of the controls at an open
    // hit (HL2) are no help text.
    var NOT_TEXT = '.copy-button, [data-copy-status], [data-help-hit-nav]';

    function blockText(node) {
        if (!node.querySelector(NOT_TEXT)) {
            return node.textContent;
        }
        var copy = node.cloneNode(true);
        Array.prototype.slice.call(copy.querySelectorAll(NOT_TEXT)).forEach(function (control) {
            control.parentNode.removeChild(control);
        });
        return copy.textContent;
    }

    function buildIndex() {
        var entries = [];
        panels.forEach(function (panel, panelOrder) {
            var label = tabLabel(panel);
            var anchor = null;
            var walker = document.createTreeWalker(panel, NodeFilter.SHOW_ELEMENT, {
                acceptNode: function (node) {
                    // The contents column repeats the headings; the copy
                    // control's status line, the controls at an open hit and
                    // the print head are no help text.
                    if (node.matches('[data-help-toc], [data-copy-status], [data-help-hit-nav], [data-help-print-head], svg')) {
                        return NodeFilter.FILTER_REJECT;
                    }
                    return NodeFilter.FILTER_ACCEPT;
                }
            });
            var node = walker.nextNode();
            while (node) {
                if (node.matches(ANCHORS)) {
                    anchor = node;
                }
                if (anchor && node.matches(BLOCKS) && !node.querySelector(BLOCKS)) {
                    var text = normalize(blockText(node));
                    if (text !== '') {
                        entries.push({
                            panel: panel,
                            panelOrder: panelOrder,
                            tab: label,
                            anchor: anchor,
                            title: anchorTitle(anchor),
                            block: node,
                            text: text,
                            folded: fold(text).text
                        });
                    }
                }
                node = walker.nextNode();
            }
        });
        return entries;
    }

    // --- Query ----------------------------------------------------------------
    // Every word of the query must occur in one block, each word or one of its
    // synonyms. The whole query is also tried as one phrase, so a message text
    // or a cause code pasted as it stands ranks first.
    var synonymGroups = (Array.isArray(i18n.synonyms) ? i18n.synonyms : []).map(function (group) {
        return group.map(function (word) {
            return fold(String(word)).text;
        });
    });

    function variants(term) {
        var result = [term];
        synonymGroups.forEach(function (group) {
            if (group.indexOf(term) !== -1) {
                group.forEach(function (word) {
                    if (result.indexOf(word) === -1) {
                        result.push(word);
                    }
                });
            }
        });
        return result;
    }

    function parseQuery(raw) {
        var phrase = fold(normalize(raw).replace(/^["„“]+|["„“]+$/g, '')).text;
        var terms = phrase === '' ? [] : phrase.split(' ').map(variants);
        return {phrase: phrase, terms: terms};
    }

    function matches(entry, query) {
        return query.terms.every(function (alternatives) {
            return alternatives.some(function (word) {
                return entry.folded.indexOf(word) !== -1;
            });
        });
    }

    function firstHit(entry, query) {
        var best = null;
        var candidates = [query.phrase];
        query.terms.forEach(function (alternatives) {
            candidates = candidates.concat(alternatives);
        });
        candidates.forEach(function (word) {
            if (word === '') {
                return;
            }
            var at = entry.folded.indexOf(word);
            if (at !== -1 && (best === null || at < best.at || (at === best.at && word.length > best.length))) {
                best = {at: at, length: word.length};
            }
        });
        return best;
    }

    // --- Results ----------------------------------------------------------------
    var search = root.querySelector('[data-help-search]');
    var input = root.querySelector('[data-help-search-input]');
    var status = root.querySelector('[data-help-search-status]');
    var results = root.querySelector('[data-help-search-results]');

    // The words to mark, longest first so the whole phrase wins over its parts;
    // a one-letter word ("a") is searched but not marked inside other words.
    function markWords(query) {
        var words = [query.phrase];
        query.terms.forEach(function (alternatives) {
            words = words.concat(alternatives);
        });
        return words.filter(function (word) {
            return word !== '' && (word.length > 1 || word === query.phrase);
        }).sort(function (a, b) {
            return b.length - a.length;
        });
    }

    // Text with the query's words marked, found in the folded form and marked
    // in the original (whole letters, so "schluessel" marks "Schlüssel").
    function appendMarked(fragment, text, words) {
        var folding = fold(text);
        var position = 0;
        var original = 0;
        while (position < folding.text.length) {
            var hit = nextWord(folding.text, words, position);
            if (hit === null) {
                break;
            }
            var range = originalRange(folding, hit.at, hit.length);
            var start = Math.max(range.start, original);
            if (range.end > start) {
                if (start > original) {
                    fragment.appendChild(document.createTextNode(text.slice(original, start)));
                }
                var mark = document.createElement('mark');
                mark.textContent = text.slice(start, range.end);
                fragment.appendChild(mark);
                original = range.end;
            }
            position = hit.at + hit.length;
            while (position < folding.text.length && folding.map[position] < original) {
                position++;
            }
        }
        if (original < text.length) {
            fragment.appendChild(document.createTextNode(text.slice(original)));
        }
    }

    function excerpt(entry, query) {
        var hit = firstHit(entry, query);
        var start = 0;
        var end = Math.min(entry.text.length, 110);
        if (hit) {
            var range = originalRange(fold(entry.text), hit.at, hit.length);
            start = Math.max(0, range.start - 70);
            end = Math.min(entry.text.length, range.end + 110);
        }
        var text = (start > 0 ? '… ' : '') + entry.text.slice(start, end) + (end < entry.text.length ? ' …' : '');
        var fragment = document.createDocumentFragment();
        appendMarked(fragment, text, markWords(query));
        return fragment;
    }

    // The hits of the current query in the order of the list (tab by tab), so
    // "Next match" and the arrow keys follow what the reader sees.
    var current = {hits: [], query: null, index: -1};

    function clearResults() {
        results.hidden = true;
        results.textContent = '';
        status.textContent = '';
        current = {hits: [], query: null, index: -1};
    }

    function hitLink(entry, position, query) {
        var item = document.createElement('li');
        var link = document.createElement('a');
        link.href = '#' + entry.anchor.id;
        link.setAttribute('data-help-hit', String(position));
        var title = document.createElement('strong');
        title.textContent = entry.title;
        var text = document.createElement('span');
        text.className = 'help-search-excerpt';
        text.appendChild(excerpt(entry, query));
        link.appendChild(title);
        link.appendChild(text);
        link.addEventListener('click', function (event) {
            event.preventDefault();
            showHit(position);
        });
        item.appendChild(link);
        return item;
    }

    function render(raw) {
        var query = parseQuery(raw);
        if (query.phrase.length < 2) {
            clearResults();
            clearMarks();
            return;
        }
        if (index === null) {
            index = buildIndex();
        }
        var hits = index.filter(function (entry) {
            return matches(entry, query);
        });
        // The literal phrase first, then page order (tab by tab).
        hits.sort(function (a, b) {
            var aPhrase = a.folded.indexOf(query.phrase) !== -1 ? 0 : 1;
            var bPhrase = b.folded.indexOf(query.phrase) !== -1 ? 0 : 1;
            return aPhrase - bPhrase || a.panelOrder - b.panelOrder;
        });
        results.textContent = '';
        clearMarks();
        if (hits.length === 0) {
            current = {hits: [], query: null, index: -1};
            status.textContent = fill(i18n.none, ':query', normalize(raw));
            results.hidden = true;
            return;
        }
        status.textContent = fill(hits.length === 1 ? i18n.results_one : i18n.results_many, ':count', hits.length);
        // Groups keep the order of their best hit: the tab with the literal
        // phrase comes first, the others follow in page order. Every hit is
        // kept (H6): the heading counts the tab's real hits, the list shows
        // the first PER_TAB and a button the rest.
        var groups = [];
        hits.forEach(function (entry) {
            var group = groups.filter(function (candidate) {
                return candidate.panel === entry.panel;
            })[0];
            if (!group) {
                group = {panel: entry.panel, tab: entry.tab, entries: []};
                groups.push(group);
            }
            group.entries.push(entry);
        });
        var ordered = [];
        groups.forEach(function (group) {
            var first = ordered.length;
            ordered = ordered.concat(group.entries);
            var heading = document.createElement('h2');
            heading.className = 'help-search-tab';
            heading.textContent = group.tab + ' (' + group.entries.length + ')';
            results.appendChild(heading);
            var list = document.createElement('ol');
            group.entries.slice(0, PER_TAB).forEach(function (entry, offset) {
                list.appendChild(hitLink(entry, first + offset, query));
            });
            results.appendChild(list);
            if (group.entries.length > PER_TAB) {
                var all = document.createElement('button');
                all.type = 'button';
                all.className = 'button button-ghost help-search-all';
                all.setAttribute('data-help-search-all', '');
                all.textContent = fill(i18n.all, ':count', group.entries.length);
                all.addEventListener('click', function () {
                    showAll(list, all, group, first, query);
                    var next = list.querySelector('[data-help-hit="' + (first + PER_TAB) + '"]');
                    if (next) {
                        next.focus();
                    }
                });
                results.appendChild(all);
            }
        });
        current = {hits: ordered, query: query, index: -1};
        results.hidden = false;
    }

    function showAll(list, button, group, first, query) {
        group.entries.slice(PER_TAB).forEach(function (entry, offset) {
            list.appendChild(hitLink(entry, first + PER_TAB + offset, query));
        });
        if (button.parentNode) {
            button.parentNode.removeChild(button);
        }
    }

    // The link of a hit in the list; a hit beyond the first PER_TAB of its tab
    // is shown first.
    function linkOf(position) {
        var link = results.querySelector('[data-help-hit="' + position + '"]');
        if (!link) {
            Array.prototype.slice.call(results.querySelectorAll('[data-help-search-all]')).forEach(function (button) {
                if (!results.querySelector('[data-help-hit="' + position + '"]')) {
                    button.click();
                }
            });
            link = results.querySelector('[data-help-hit="' + position + '"]');
        }
        return link;
    }

    // --- Showing a hit ----------------------------------------------------------
    // The jump goes through the fragment, so core.js selects the tab, scrolls
    // and moves the focus as for any other help link; this only adds the mark
    // on the block that matched, brings that block into view and puts the
    // controls back to the list and to the next hit beside it (H5).
    var hitNav = null;
    var describedBlock = null;
    var hitCall = 0;

    function clearMarks() {
        Array.prototype.slice.call(root.querySelectorAll('mark.help-hit')).forEach(function (mark) {
            var parent = mark.parentNode;
            parent.replaceChild(document.createTextNode(mark.textContent), mark);
            parent.normalize();
        });
        Array.prototype.slice.call(root.querySelectorAll('.help-hit-block')).forEach(function (block) {
            block.classList.remove('help-hit-block');
        });
        if (hitNav && hitNav.parentNode) {
            hitNav.parentNode.removeChild(hitNav);
        }
        hitNav = null;
        if (describedBlock) {
            describedBlock.removeAttribute('id');
            describedBlock = null;
        }
    }

    function markIn(block, query) {
        var words = markWords(query);
        var walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
            acceptNode: function (text) {
                return text.parentElement && text.parentElement.closest(NOT_TEXT)
                    ? NodeFilter.FILTER_REJECT
                    : NodeFilter.FILTER_ACCEPT;
            }
        });
        var node = walker.nextNode();
        while (node) {
            var folding = fold(node.nodeValue);
            for (var i = 0; i < words.length; i++) {
                var at = folding.text.indexOf(words[i]);
                if (at !== -1) {
                    var range = originalRange(folding, at, words[i].length);
                    var dom = document.createRange();
                    dom.setStart(node, range.start);
                    dom.setEnd(node, range.end);
                    var mark = document.createElement('mark');
                    mark.className = 'help-hit';
                    dom.surroundContents(mark);
                    return mark;
                }
            }
            node = walker.nextNode();
        }
        return null;
    }

    function navButton(text, attribute, action) {
        var button = document.createElement('button');
        button.type = 'button';
        button.className = 'button button-ghost';
        button.setAttribute(attribute, '');
        button.textContent = text;
        button.addEventListener('click', action);
        return button;
    }

    // The controls stand after the matched block where its parent takes them
    // (a paragraph, a heading, a question), inside it where it does not (a list
    // item, a cell). The focused control carries the block as its description,
    // so a screen reader still hears the hit after the focus moved there.
    function placeNav(block, position) {
        hitNav = document.createElement('span');
        hitNav.className = 'help-hit-nav';
        hitNav.setAttribute('data-help-hit-nav', '');
        hitNav.appendChild(navButton(i18n.back, 'data-help-hit-back', function () {
            backToList(position);
        }));
        var next = null;
        if (position + 1 < current.hits.length) {
            next = navButton(i18n.next, 'data-help-hit-next', function () {
                showHit(position + 1);
            });
            hitNav.appendChild(next);
        }
        if (block.matches('li, td, th, dt, dd')) {
            block.appendChild(hitNav);
        } else {
            block.insertAdjacentElement('afterend', hitNav);
        }
        if (!block.id) {
            block.id = 'help-hit-text';
            describedBlock = block;
        }
        Array.prototype.slice.call(hitNav.querySelectorAll('button')).forEach(function (button) {
            button.setAttribute('aria-describedby', block.id);
        });
        return next || hitNav.querySelector('button');
    }

    function backToList(position) {
        var link = linkOf(position);
        window.scrollTo(0, 0);
        if (link) {
            link.focus();
        } else {
            input.focus();
        }
    }

    function showHit(position) {
        var entry = current.hits[position];
        var query = current.query;
        if (!entry || !query) {
            return;
        }
        clearMarks();
        current.index = position;
        openDetails(entry.block);
        var id = entry.anchor.id;
        // N1: only the latest call marks and moves the focus. A second call
        // before the frames of the first have run (a double click on a hit
        // whose section is already the address) left two sets of controls
        // and a nested mark, of which clearMarks() knew only the last.
        hitCall += 1;
        var call = hitCall;
        // After core.js has jumped to the section (its focus and scroll run one
        // frame after the hashchange), the matched block is brought into view
        // and the focus moves to "Next match" (or "Back to the matches").
        function markAfterJump() {
            window.requestAnimationFrame(function () {
                window.requestAnimationFrame(function () {
                    if (call !== hitCall) {
                        return;
                    }
                    entry.block.classList.add('help-hit-block');
                    var mark = markIn(entry.block, query);
                    var control = placeNav(entry.block, position);
                    (mark || entry.block).scrollIntoView({block: 'center'});
                    control.focus({preventScroll: true});
                });
            });
        }
        if (window.location.hash === '#' + id) {
            // The same fragment fires no hashchange: select the tab directly.
            var tab = root.querySelector('[data-tab-target="' + entry.panel.id + '"]');
            if (tab && tab.getAttribute('aria-selected') !== 'true') {
                tab.click();
                window.history.replaceState(null, '', '#' + id);
            }
            markAfterJump();
        } else {
            window.addEventListener('hashchange', function once() {
                window.removeEventListener('hashchange', once);
                markAfterJump();
            });
            window.location.hash = id;
        }
    }

    // The controls of the list the arrow keys walk: hit links and the buttons
    // that show the rest of a tab, in the order of the list.
    function listControls() {
        return Array.prototype.slice.call(results.querySelectorAll('a[data-help-hit], button[data-help-search-all]'));
    }

    // HL2/H10: "/" reaches the field from anywhere on the page that is no
    // field itself.
    function typingTarget(target) {
        return target instanceof Element && (target.isContentEditable || target.matches('input, textarea, select'));
    }

    if (search && input && status && results) {
        search.hidden = false;
        var timer = 0;
        input.addEventListener('input', function () {
            window.clearTimeout(timer);
            timer = window.setTimeout(function () {
                render(input.value);
            }, 150);
        });
        input.addEventListener('keydown', function (event) {
            if (event.isComposing) {
                return;
            }
            if (event.key === 'Escape' && input.value !== '') {
                event.preventDefault();
                window.clearTimeout(timer);
                input.value = '';
                clearResults();
                clearMarks();
            } else if (event.key === 'Enter') {
                // H5: Enter opens the first hit.
                event.preventDefault();
                window.clearTimeout(timer);
                render(input.value);
                if (current.hits.length > 0) {
                    showHit(0);
                }
            } else if (event.key === 'ArrowDown') {
                var controls = listControls();
                if (controls.length > 0 && !results.hidden) {
                    event.preventDefault();
                    controls[0].focus();
                }
            }
        });
        results.addEventListener('keydown', function (event) {
            var controls = listControls();
            var at = controls.indexOf(document.activeElement);
            if (at === -1) {
                return;
            }
            if (event.key === 'ArrowDown' && at + 1 < controls.length) {
                event.preventDefault();
                controls[at + 1].focus();
            } else if (event.key === 'ArrowUp') {
                event.preventDefault();
                (at === 0 ? input : controls[at - 1]).focus();
            } else if (event.key === 'Escape') {
                event.preventDefault();
                input.focus();
            }
        });
        document.addEventListener('keydown', function (event) {
            if (event.key !== '/' || event.defaultPrevented || event.ctrlKey || event.altKey || event.metaKey || typingTarget(event.target)) {
                return;
            }
            event.preventDefault();
            input.focus();
            input.select();
        });
    }

    // --- Contents column --------------------------------------------------------
    // The entry of the section being read carries aria-current="location": the
    // last marked heading of the visible tab that has reached the upper fifth
    // below the sticky rows. The band absorbs where an engine stops a jump
    // (its scroll margin may still use the CSS fallback when it scrolls).
    function visiblePanel() {
        return panels.filter(function (panel) {
            return !panel.hidden && !panel.hasAttribute('hidden');
        })[0] || null;
    }

    var spyScheduled = false;

    function updateSpy() {
        spyScheduled = false;
        var panel = visiblePanel();
        if (!panel) {
            return;
        }
        var toc = panel.querySelector('[data-help-toc]');
        if (!toc) {
            return;
        }
        var edge = stickyOffset().total + Math.max(48, window.innerHeight / 5);
        var links = Array.prototype.slice.call(toc.querySelectorAll('a[href*="#help-"]'));
        var current = null;
        links.forEach(function (link) {
            var id = link.getAttribute('href').split('#')[1] || '';
            var target = document.getElementById(id);
            if (target && target.getBoundingClientRect().top <= edge) {
                current = link;
            }
        });
        if (!current && links.length > 0) {
            current = links[0];
        }
        var changed = false;
        links.forEach(function (link) {
            if (link === current) {
                if (link.getAttribute('aria-current') !== 'location') {
                    changed = true;
                }
                link.setAttribute('aria-current', 'location');
            } else {
                link.removeAttribute('aria-current');
            }
        });
        if (changed && current) {
            keepEntryInView(toc, current);
        }
    }

    // HL1/H2: on a wide screen the contents column scrolls in itself under its
    // head (help.css); the current entry is kept in view below the head. Only
    // the column's own scroll position changes, never the page's, and only
    // when the current entry changes (or an entry takes the keyboard focus),
    // so a reader who scrolls the column by hand is not pulled back while the
    // page stands still. It jumps without animation, which also suits
    // prefers-reduced-motion.
    function keepEntryInView(toc, link) {
        if (toc.scrollHeight <= toc.clientHeight) {
            return;
        }
        var box = toc.getBoundingClientRect();
        var head = toc.querySelector('.help-toc-head');
        var top = head && head.getBoundingClientRect().height > 0 ? head.getBoundingClientRect().bottom : box.top;
        var bottom = box.bottom;
        var entry = link.getBoundingClientRect();
        var margin = Math.min(48, (bottom - top) / 4);
        if (entry.top < top + margin) {
            toc.scrollTop -= top + margin - entry.top;
        } else if (entry.bottom > bottom - margin) {
            toc.scrollTop += entry.bottom - (bottom - margin);
        }
    }

    panels.forEach(function (panel) {
        var toc = panel.querySelector('[data-help-toc]');
        if (toc) {
            toc.addEventListener('focusin', function (event) {
                var link = event.target.closest('ol a');
                if (link) {
                    // After the browser's own scroll to the focused entry,
                    // which may leave it under the head.
                    window.requestAnimationFrame(function () {
                        keepEntryInView(toc, link);
                    });
                }
            });
        }
    });

    function scheduleSpy() {
        if (!spyScheduled) {
            spyScheduled = true;
            window.requestAnimationFrame(updateSpy);
        }
    }

    window.addEventListener('scroll', scheduleSpy, {passive: true});
    window.addEventListener('resize', scheduleSpy);
    window.addEventListener('hashchange', scheduleSpy);
    if (tabList) {
        tabList.addEventListener('click', scheduleSpy);
    }
    panels.forEach(function (panel) {
        panel.addEventListener('beforematch', scheduleSpy);
    });
    scheduleSpy();

    // --- Print ----------------------------------------------------------------
    // help.css prints the help text of the open tab only; the button is the
    // way to it for a reader who does not know the browser's print command.
    Array.prototype.slice.call(root.querySelectorAll('[data-help-print]')).forEach(function (button) {
        button.hidden = false;
        button.addEventListener('click', function () {
            window.print();
        });
    });

    // A closed FAQ answer would print as its question alone: open them for the
    // print and close again the ones that were closed.
    var openedForPrint = [];
    window.addEventListener('beforeprint', function () {
        var panel = visiblePanel();
        openedForPrint = panel ? Array.prototype.slice.call(panel.querySelectorAll('details:not([open])')) : [];
        openedForPrint.forEach(function (details) {
            details.open = true;
        });
    });
    window.addEventListener('afterprint', function () {
        openedForPrint.forEach(function (details) {
            details.open = false;
        });
        openedForPrint = [];
    });
}());
