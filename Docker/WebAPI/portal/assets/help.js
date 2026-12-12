// Help page (AU8): search over every rendered tab, the hit marked where the
// jump lands, the table of contents that follows the reader (its list kept on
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

    var MAX_HITS = 50;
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

    function lower(text) {
        return text.toLocaleLowerCase();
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

    // The words of a copy control ("Kopieren") are no help text.
    function blockText(node) {
        if (!node.querySelector('.copy-button, [data-copy-status]')) {
            return node.textContent;
        }
        var copy = node.cloneNode(true);
        Array.prototype.slice.call(copy.querySelectorAll('.copy-button, [data-copy-status]')).forEach(function (control) {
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
                    // control's status line is no help text.
                    if (node.matches('[data-help-toc], [data-copy-status], svg')) {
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
                            lower: lower(text)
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
            return lower(String(word));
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
        var phrase = lower(normalize(raw).replace(/^["„“]+|["„“]+$/g, ''));
        var terms = phrase === '' ? [] : phrase.split(' ').map(variants);
        return {phrase: phrase, terms: terms};
    }

    function matches(entry, query) {
        return query.terms.every(function (alternatives) {
            return alternatives.some(function (word) {
                return entry.lower.indexOf(word) !== -1;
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
            var at = entry.lower.indexOf(word);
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

    function excerpt(entry, query) {
        var hit = firstHit(entry, query);
        var start = hit ? Math.max(0, hit.at - 70) : 0;
        var end = Math.min(entry.text.length, (hit ? hit.at + hit.length : 0) + 110);
        var text = (start > 0 ? '… ' : '') + entry.text.slice(start, end) + (end < entry.text.length ? ' …' : '');
        var words = markWords(query);
        var fragment = document.createDocumentFragment();
        var textLower = lower(text);
        var position = 0;
        while (position < text.length) {
            var next = -1;
            var length = 0;
            words.forEach(function (word) {
                var at = textLower.indexOf(word, position);
                if (at !== -1 && (next === -1 || at < next || (at === next && word.length > length))) {
                    next = at;
                    length = word.length;
                }
            });
            if (next === -1) {
                fragment.appendChild(document.createTextNode(text.slice(position)));
                break;
            }
            if (next > position) {
                fragment.appendChild(document.createTextNode(text.slice(position, next)));
            }
            var mark = document.createElement('mark');
            mark.textContent = text.slice(next, next + length);
            fragment.appendChild(mark);
            position = next + length;
        }
        return fragment;
    }

    function clearResults() {
        results.hidden = true;
        results.textContent = '';
        status.textContent = '';
    }

    function render(raw) {
        var query = parseQuery(raw);
        if (query.phrase.length < 2) {
            clearResults();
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
            var aPhrase = a.lower.indexOf(query.phrase) !== -1 ? 0 : 1;
            var bPhrase = b.lower.indexOf(query.phrase) !== -1 ? 0 : 1;
            return aPhrase - bPhrase || a.panelOrder - b.panelOrder;
        });
        results.textContent = '';
        if (hits.length === 0) {
            status.textContent = fill(i18n.none, ':query', normalize(raw));
            results.hidden = true;
            return;
        }
        status.textContent = fill(hits.length === 1 ? i18n.results_one : i18n.results_many, ':count', hits.length);
        var shown = hits.slice(0, MAX_HITS);
        var groups = [];
        shown.forEach(function (entry) {
            var group = groups.filter(function (candidate) {
                return candidate.panel === entry.panel;
            })[0];
            if (!group) {
                group = {panel: entry.panel, tab: entry.tab, entries: []};
                groups.push(group);
            }
            group.entries.push(entry);
        });
        // Groups keep the order of their best hit: the tab with the literal
        // phrase comes first, the others follow in page order.
        groups.forEach(function (group) {
            var heading = document.createElement('h2');
            heading.className = 'help-search-tab';
            heading.textContent = group.tab + ' (' + group.entries.length + ')';
            results.appendChild(heading);
            var list = document.createElement('ol');
            group.entries.forEach(function (entry) {
                var item = document.createElement('li');
                var link = document.createElement('a');
                link.href = '#' + entry.anchor.id;
                link.setAttribute('data-help-hit', '');
                var title = document.createElement('strong');
                title.textContent = entry.title;
                var text = document.createElement('span');
                text.className = 'help-search-excerpt';
                text.appendChild(excerpt(entry, query));
                link.appendChild(title);
                link.appendChild(text);
                link.addEventListener('click', function (event) {
                    event.preventDefault();
                    showHit(entry, query);
                });
                item.appendChild(link);
                list.appendChild(item);
            });
            results.appendChild(list);
        });
        if (hits.length > shown.length) {
            var more = document.createElement('p');
            more.className = 'muted';
            more.textContent = fill(i18n.more, ':count', hits.length - shown.length);
            results.appendChild(more);
        }
        results.hidden = false;
    }

    // --- Showing a hit ----------------------------------------------------------
    // The jump goes through the fragment, so core.js selects the tab, scrolls
    // and moves the focus as for any other help link; this only adds the mark
    // on the block that matched and brings that block into view.
    function clearMarks() {
        Array.prototype.slice.call(root.querySelectorAll('mark.help-hit')).forEach(function (mark) {
            var parent = mark.parentNode;
            parent.replaceChild(document.createTextNode(mark.textContent), mark);
            parent.normalize();
        });
        Array.prototype.slice.call(root.querySelectorAll('.help-hit-block')).forEach(function (block) {
            block.classList.remove('help-hit-block');
        });
    }

    function markIn(block, query) {
        var words = markWords(query);
        var walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
            acceptNode: function (text) {
                return text.parentElement && text.parentElement.closest('.copy-button, [data-copy-status]')
                    ? NodeFilter.FILTER_REJECT
                    : NodeFilter.FILTER_ACCEPT;
            }
        });
        var node = walker.nextNode();
        while (node) {
            var textLower = lower(node.nodeValue);
            for (var i = 0; i < words.length; i++) {
                var at = textLower.indexOf(words[i]);
                if (at !== -1) {
                    var range = document.createRange();
                    range.setStart(node, at);
                    range.setEnd(node, at + words[i].length);
                    var mark = document.createElement('mark');
                    mark.className = 'help-hit';
                    range.surroundContents(mark);
                    return mark;
                }
            }
            node = walker.nextNode();
        }
        return null;
    }

    function showHit(entry, query) {
        clearMarks();
        openDetails(entry.block);
        var id = entry.anchor.id;
        // After core.js has jumped to the section (its focus and scroll run one
        // frame after the hashchange), the matched block is brought into view.
        function markAfterJump() {
            window.requestAnimationFrame(function () {
                window.requestAnimationFrame(function () {
                    entry.block.classList.add('help-hit-block');
                    var mark = markIn(entry.block, query);
                    (mark || entry.block).scrollIntoView({block: 'center'});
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
            if (event.key === 'Escape' && input.value !== '') {
                event.preventDefault();
                input.value = '';
                clearResults();
                clearMarks();
            }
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
