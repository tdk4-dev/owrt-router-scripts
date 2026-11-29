'use strict';
'require view';
'require fs';
'require ui';

return view.extend({
	handleOpen: function() {
		return fs.exec('/usr/sbin/vpn-ui', [ 'setup-reopen' ]).then(function(result) {
			var data = JSON.parse(result.stdout || '{}');
			if (!data.ok || !/^[0-9a-f]{64}$/.test(data.token))
				throw new Error(data.error || _('Could not open a setup session.'));
			window.location.assign('/setup/#reopen=' + data.token);
		}).catch(function(error) {
			ui.addNotification(null, E('p', {}, error.message));
		});
	},

	render: function() {
		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Router Setup')),
			E('p', {}, _('Open a one-time setup session to change the root password and optionally replace SSH keys. The session expires after 10 minutes.')),
			E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'disabled': L.hasViewPermission() ? null : true,
				'click': ui.createHandlerFn(this, 'handleOpen')
			}, _('Open setup assistant'))
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
