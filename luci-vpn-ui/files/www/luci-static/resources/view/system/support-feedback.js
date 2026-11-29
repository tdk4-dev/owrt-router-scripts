'use strict';
'require view';
'require fs';
'require ui';

var diagnosticFields = {
	router_ui_version: _('Router UI version'),
	openwrt_version: _('OpenWrt version'),
	storage_free_mib: _('Free persistent storage (MiB)'),
	xray_state: _('Xray'),
	dns_service_state: _('DNS service'),
	adguard_state: _('AdGuardHome'),
	tailscale_state: _('Tailscale')
};

return view.extend({
	handlePreview: function() {
		return fs.exec('/usr/sbin/vpn-ui-readonly', [ 'support-diagnostics' ]).then(function(result) {
			var data = JSON.parse(result.stdout || '{}');
			if (!data.ok || data.schema_version !== 1 || !data.diagnostics)
				throw new Error(_('Support diagnostics are unavailable.'));
			this.diagnostics = {};
			Object.keys(diagnosticFields).forEach(function(key) {
				var value = data.diagnostics[key];
				if (typeof value === 'string' || typeof value === 'number' || value === null)
					this.diagnostics[key] = value;
			}, this);
			var previous = this.preview.querySelectorAll('input[data-diagnostic]');
			var selections = new Map(Array.from(previous, function(input) {
				return [ input.dataset.diagnostic, input.checked ];
			}));
			this.preview.replaceChildren(E('ul', {}, Object.keys(this.diagnostics).map(function(key) {
				return E('li', {}, E('label', {}, [
					E('input', {
						'type': 'checkbox', 'data-diagnostic': key,
						'checked': selections.get(key) === false ? null : true
					}),
					' %s: %s'.format(diagnosticFields[key], this.diagnostics[key] ?? '-')
				]));
			}, this)));
			this.exportButton.disabled = false;
		}.bind(this)).catch(function(error) {
			ui.addNotification(null, E('p', {}, error.message));
		});
	},

	handleExport: function() {
		var title = this.titleField.value.trim();
		var description = this.description.value.trim();
		if (!title || !description) {
			ui.addNotification(null, E('p', {}, _('Enter a title and description.')));
			return;
		}
		var diagnostics = {};
		this.preview.querySelectorAll('input[data-diagnostic]:checked').forEach(function(input) {
			var name = input.dataset.diagnostic;
			if (Object.hasOwn(diagnosticFields, name) && Object.hasOwn(this.diagnostics, name))
				diagnostics[name] = this.diagnostics[name];
		}, this);
		var bundle = { schema_version: 1, kind: this.kind.value, category: this.category.value,
			title: title, description: description, diagnostics: diagnostics };
		var url = URL.createObjectURL(new Blob([ JSON.stringify(bundle, null, 2) + '\n' ],
			{ type: 'application/json' }));
		E('a', { 'href': url, 'download': 'premier-router-support-bundle.json' }).click();
		window.setTimeout(function() { URL.revokeObjectURL(url); }, 1000);
	},

	render: function() {
		var options = function(items) {
			return items.map(function(item) { return E('option', { 'value': item[0] }, item[1]); });
		};
		this.kind = E('select', { 'id': 'support-kind' }, options([
			[ 'problem', _('Report a problem') ], [ 'improvement', _('Suggest an improvement') ]
		]));
		this.category = E('select', { 'id': 'support-category' }, options([
			[ 'vpn', _('VPN') ], [ 'internet', _('Internet connectivity') ], [ 'wifi', _('Wi-Fi') ],
			[ 'dns', _('DNS / filtering') ], [ 'updates', _('Updates') ], [ 'setup', _('Setup') ],
			[ 'tailscale', _('Tailscale') ], [ 'other', _('Other') ]
		]));
		this.titleField = E('input', { 'id': 'support-title', 'type': 'text', 'maxlength': 160 });
		this.description = E('textarea', { 'id': 'support-description', 'rows': 8, 'maxlength': 8000 });
		this.preview = E('div', { 'id': 'support-preview', 'aria-live': 'polite' });
		this.exportButton = E('button', {
			'id': 'support-export', 'type': 'button', 'class': 'btn cbi-button',
			'disabled': true, 'click': ui.createHandlerFn(this, 'handleExport')
		}, _('Download support bundle'));

		var field = function(label, control) {
			return E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': control.id }, label),
				E('div', { 'class': 'cbi-value-field' }, control)
			]);
		};
		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Support & Feedback')),
			E('p', {}, _('Create a local support bundle to share with support.')),
			field(_('Request type'), this.kind),
			field(_('Category'), this.category),
			field(_('Title'), this.titleField),
			field(_('Description'), this.description),
			E('button', {
				'id': 'support-preview-button', 'type': 'button', 'class': 'btn cbi-button',
				'click': ui.createHandlerFn(this, 'handlePreview')
			}, _('Preview diagnostics')),
			this.preview,
			this.exportButton
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
