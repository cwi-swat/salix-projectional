/**
 * Client-side support for salix-projectional editors.
 *
 * Registers event decoders on a Salix instance:
 *  - projKey:   keydown -> "C-M-S-Key" strings (C = ctrl/cmd, M = alt, S = shift for non-printables),
 *               function keys other than F8 and F12 are left to the browser;
 *               default browser behavior is prevented for keys sent to the server.
 *  - projClick: click that does not bubble to enclosing nodes.
 *  - projPaste: paste -> the clipboard text.
 *  - projCopy / projCut: put the text of the selected node on the clipboard.
 * and keeps the editor focused, with the selection scrolled into view, after every render.
 */

// Keys left to the browser when pressed with ctrl/cmd (clipboard is handled through events).
const PROJ_BROWSER_KEYS = ['c', 'x', 'v', 'a', 'r', 'l', 't', 'w', 'q', 'n', '+', '-', '=', '0'];

// Function keys sent to the server (go to definition, next/previous problem).
const PROJ_SERVER_FKEYS = ['F8', 'F12'];

function projSelectionText() {
	const sel = document.querySelector('.proj-editor .sel');
	return sel ? sel.getAttribute('data-text') : null;
}

function projCopyTo(e) {
	const text = projSelectionText();
	if (text !== null && e.clipboardData) {
		e.clipboardData.setData('text/plain', text);
		e.preventDefault();
		return true;
	}
	return false;
}

function installProjectional(salix) {
	Object.assign(salix.Decoders, {
		projKey: args => e => {
			if (e.isComposing) return;
			const k = e.key;
			if (['Shift', 'Control', 'Alt', 'Meta', 'CapsLock', 'Dead', 'Unidentified'].includes(k)) return;
			const cmd = e.ctrlKey || e.metaKey;
			if (cmd && PROJ_BROWSER_KEYS.includes(k.toLowerCase())) return;
			// function keys go to the browser, except those of the analysis keymap (F8, F12)
			if (/^F[0-9]+$/.test(k) && !PROJ_SERVER_FKEYS.includes(k)) return;
			const name = (cmd ? 'C-' : '') + (e.altKey ? 'M-' : '')
				+ (e.shiftKey && k.length > 1 ? 'S-' : '') + k;
			e.preventDefault();
			return {type: 'string', value: name};
		},

		projClick: args => e => {
			e.stopPropagation();
			return {type: 'nothing'};
		},

		projPaste: args => e => {
			e.preventDefault();
			const data = e.clipboardData || window.clipboardData;
			return {type: 'string', value: data.getData('text/plain')};
		},

		projCopy: args => e => {
			projCopyTo(e);
			return undefined; // nothing to tell the server
		},

		projCut: args => e => {
			return projCopyTo(e) ? {type: 'nothing'} : undefined;
		}
	});

	const render = salix.render.bind(salix);
	salix.render = patch => {
		render(patch);
		projAfterRender();
	};
}

function projAfterRender() {
	const editor = document.querySelector('.proj-editor');
	if (!editor) return;
	const active = document.activeElement;
	if (!active || active === document.body || active.closest('.proj-side') || active.closest('.proj-bottom')) {
		editor.focus({preventScroll: true});
	}
	const sel = editor.querySelector('.sel');
	if (sel) {
		sel.scrollIntoView({block: 'nearest', inline: 'nearest'});
	}
}
