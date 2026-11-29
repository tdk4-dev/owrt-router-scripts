import { setLanguage, t } from './i18n.js';

let steps = [];
let catalog;

const state = {
  ready: false,
  language: /^ru(?:-|$)/i.test(navigator.language) ? 'ru' : 'en',
  reopened: false,
  closed: false,
  step: 0,
  errors: [],
  applying: false,
  applied: null,
  adguardAvailable: false,
  wifiBands: [],
  filterQuery: '',
  router: {
    hostname: 'openwrt-fin0',
    lanIp: '10.77.0.1',
    firmware: 'OpenWrt 24.10.5 x86/64'
  },
  filters: [],
  form: {
    router: { hostname: 'openwrt-fin0' },
    wifi: {
      enabled: false, ssid: '', security: 'sae-mixed', password: '',
      country: '', channel2g: 'auto', channel5g: 'auto',
      enable2g: false, enable5g: false, hidden: false, isolate: false
    },
    account: {
      login: 'root',
      password: '',
      passwordConfirm: '',
      authorizedKeys: ''
    },
    vpn: {
      enabled: true,
      vlessUrl: ''
    },
    adguard: {
      enabled: false,
      selectedFilterIds: []
    },
    tailscale: {
      enabled: false,
      loginServer: 'https://headscale.example.com',
      authKey: ''
    }
  }
};

const app = document.querySelector('#app');
const routerApiMode = window.location.pathname.startsWith('/setup/');
const setupToken = routerApiMode ? new URLSearchParams(window.location.hash.slice(1)).get('reopen') : null;
if (setupToken !== null)
  window.history.replaceState(null, '', window.location.pathname + window.location.search);

function setupHeaders(headers = {}) {
  if (setupToken)
    headers.Authorization = 'Bearer ' + setupToken;
  return headers;
}

function apiUrl(action) {
  if (routerApiMode)
    return `/cgi-bin/firstboot-setup?action=${encodeURIComponent(action)}`;
  return `/api/${encodeURIComponent(action)}`;
}

function escapeHtml(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function attr(value) {
  return escapeHtml(value);
}

function selectedFilters() {
  const selected = new Set(state.form.adguard.selectedFilterIds);
  return state.filters.filter(filter => selected.has(filter.id));
}

function writeNested(path, value) {
  const parts = path.split('.');
  let target = state.form;
  for (let i = 0; i < parts.length - 1; i += 1)
    target = target[parts[i]];
  target[parts[parts.length - 1]] = value;
}

function clearErrorsInPlace() {
  state.errors = [];
  document.querySelector('.errors')?.remove();
}

function updateNested(path, value) {
  writeNested(path, value);
  clearErrorsInPlace();
}

function setNested(path, value) {
  writeNested(path, value);
  state.errors = [];
  render();
}

function trimInput(value) {
  return value.replace(/^[\t\n\v\f\r ]+|[\t\n\v\f\r ]+$/g, '');
}

function normalizedForm() {
  const form = structuredClone(state.form);
  for (const field of catalog.normalization.trim_ascii) {
    const [section, option] = field.split('.');
    form[section][option] = trimInput(form[section][option]);
  }
  return form;
}

function validateStep(index = state.step) {
  const errors = [];
  const form = state.form;
  const id = steps[index].id;

  if (id === 'account') {
    if (!state.reopened && !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(trimInput(form.router.hostname)))
      errors.push('error.hostname');
    if (!trimInput(form.account.login))
      errors.push('error.loginRequired');
    if (trimInput(form.account.login) !== 'root')
      errors.push('error.loginInvalid');
    if ([...form.account.password].length < 8 || /[\r\n]/.test(form.account.password))
      errors.push('error.passwordTooShort');
    if (form.account.password !== form.account.passwordConfirm)
      errors.push('error.passwordMismatch');
  }

  if (id === 'wifi' && form.wifi.enabled) {
    const wifi = form.wifi;
    const bytes = new TextEncoder();
    const ssidLength = bytes.encode(trimInput(wifi.ssid)).length;
    if (!ssidLength || ssidLength > 32)
      errors.push('error.wifiSsid');
    if (wifi.security !== 'none' && (bytes.encode(wifi.password).length < 8 || bytes.encode(wifi.password).length > 63))
      errors.push('error.wifiPassword');
    if (!/^[a-z]{2}$/i.test(trimInput(wifi.country)))
      errors.push('error.wifiCountry');
    const selected = state.wifiBands.filter(band => wifi['enable' + band]);
    if (!selected.length || !catalog.wifi.security.includes(wifi.security) ||
        selected.some(band => !catalog.wifi.channels[band].includes(wifi['channel' + band])))
      errors.push('error.wifiOptions');
  }

  if (id === 'vpn' && form.vpn.enabled) {
    const vpnUrl = trimInput(form.vpn.vlessUrl);
    if (!vpnUrl.startsWith('vless://') && !vpnUrl.startsWith('https://'))
      errors.push('error.vpnLink');
  }

  if (id === 'adguard' && state.adguardAvailable && form.adguard.enabled && selectedFilters().length === 0)
    errors.push('error.filterRequired');

  if (id === 'tailscale' && form.tailscale.enabled) {
    if (!trimInput(form.tailscale.loginServer).startsWith('https://'))
      errors.push('error.tailscaleUrl');
    if (!trimInput(form.tailscale.authKey))
      errors.push('error.tailscaleKey');
  }

  return errors;
}

function canJumpTo(index) {
  if (index <= state.step)
    return true;

  for (let i = 0; i < index; i += 1) {
    if (validateStep(i).length)
      return false;
  }
  return true;
}

function goTo(index) {
  if (!canJumpTo(index))
    return;
  state.step = index;
  state.errors = [];
  render();
}

function nextStep() {
  const errors = validateStep();
  if (errors.length) {
    state.errors = errors;
    render();
    return;
  }

  if (state.step < steps.length - 1) {
    state.step += 1;
    state.errors = [];
    render();
  }
}

function previousStep() {
  if (state.step > 0) {
    state.step -= 1;
    state.errors = [];
    render();
  }
}

function toggleFilter(id, checked) {
  const selected = new Set(state.form.adguard.selectedFilterIds);
  if (checked)
    selected.add(id);
  else
    selected.delete(id);
  state.form.adguard.selectedFilterIds = Array.from(selected);
  clearErrorsInPlace();
  refreshAdguardFilterList();
}

function useRouterDefaults() {
  state.form.adguard.selectedFilterIds = state.filters
    .filter(filter => filter.enabled)
    .map(filter => filter.id);
  state.filterQuery = '';
  state.errors = [];
  const search = document.querySelector('#filter-search');
  if (search)
    search.value = '';
  refreshAdguardFilterList();
}

function selectVisibleFilters() {
  const selected = new Set(state.form.adguard.selectedFilterIds);
  filteredFilters().forEach(filter => selected.add(filter.id));
  state.form.adguard.selectedFilterIds = Array.from(selected);
  refreshAdguardFilterList();
}

function filteredFilters() {
  const query = state.filterQuery.trim().toLowerCase();
  if (!query)
    return state.filters;
  return state.filters.filter(filter => {
    return filter.name.toLowerCase().includes(query) ||
      filter.url.toLowerCase().includes(query) ||
      t('adguard.category.' + filter.category).toLowerCase().includes(query);
  });
}

function groupFilters(filters) {
  return filters.reduce((groups, filter) => {
    const key = filter.category || 'other';
    if (!groups[key])
      groups[key] = [];
    groups[key].push(filter);
    return groups;
  }, {});
}

function renderFilterRows() {
  const selected = new Set(state.form.adguard.selectedFilterIds);
  const filters = filteredFilters();
  const groups = groupFilters(filters);

  return Object.keys(groups).map(category => {
    const body = groups[category].map(filter => `
      <label class="filter-row ${selected.has(filter.id) ? 'filter-selected' : ''}">
        <input
          type="checkbox"
          data-filter-id="${attr(filter.id)}"
          ${selected.has(filter.id) ? 'checked' : ''}>
        <span>
          <span class="filter-name">${escapeHtml(filter.name)}</span>
          <span class="filter-url">${escapeHtml(filter.url)}</span>
        </span>
        ${filter.enabled ? `<span class="badge good">${t('adguard.defaultFilter')}</span>` : `<span class="badge">${t('adguard.availableFilter')}</span>`}
      </label>
    `).join('');
    return `<div class="filter-group">${t('adguard.category.' + category)}</div>${body}`;
  }).join('') || `<div class="hint">${t('adguard.noMatches')}</div>`;
}

function refreshAdguardFilterList() {
  const summary = document.querySelector('#filter-selection-summary');
  const list = document.querySelector('#filter-list');

  if (summary)
    summary.textContent = t('adguard.selected', { count: state.form.adguard.selectedFilterIds.length, total: state.filters.length });
  if (list)
    list.innerHTML = renderFilterRows();
}

function inputField({ id, label, type = 'text', value, path, hint = '', autocomplete = '', readOnly = false }) {
  return `
    <div class="field">
      <label for="${id}">${escapeHtml(label)}</label>
      <input
        id="${id}"
        type="${type}"
        value="${attr(value)}"
        data-path="${attr(path)}"
        autocomplete="${attr(autocomplete)}" ${readOnly ? 'readonly' : ''}>
      ${hint ? `<div class="hint">${escapeHtml(hint)}</div>` : ''}
    </div>
  `;
}

function textareaField({ id, label, value, path, hint = '' }) {
  return `
    <div class="field full">
      <label for="${id}">${escapeHtml(label)}</label>
      <textarea id="${id}" data-path="${attr(path)}" spellcheck="false">${escapeHtml(value)}</textarea>
      ${hint ? `<div class="hint">${escapeHtml(hint)}</div>` : ''}
    </div>
  `;
}

function renderAccount() {
  const account = state.form.account;
  return `
    <div class="form-grid">
      ${!state.reopened ? inputField({
        id: 'router-hostname',
        label: t('router.hostname'),
        value: state.form.router.hostname,
        path: 'router.hostname',
        autocomplete: 'off'
      }) : ''}
      ${inputField({
        id: 'account-login',
        readOnly: true,
        label: t('account.login'),
        value: account.login,
        path: 'account.login',
        autocomplete: 'username',
        hint: t('account.loginHint')
      })}
      ${inputField({
        id: 'account-password',
        label: t('account.password'),
        type: 'password',
        value: account.password,
        path: 'account.password',
        autocomplete: 'new-password'
      })}
      ${inputField({
        id: 'account-password-confirm',
        label: t('account.confirm'),
        type: 'password',
        value: account.passwordConfirm,
        path: 'account.passwordConfirm',
        autocomplete: 'new-password'
      })}
      <div class="field">
        <label>${t('router.address')}</label>
        <div class="badge good">http://${escapeHtml(state.router.lanIp)}</div>
        <div class="hint">${t('router.addressHint')}</div>
      </div>
      ${textareaField({
        id: 'authorized-keys',
        label: t('account.authorizedKeys'),
        value: account.authorizedKeys,
        path: 'account.authorizedKeys',
        hint: t('account.keysHint')
      })}
    </div>
  `;
}

function selectField(id, label, path, value, options) {
  return `
    <div class="field">
      <label for="${id}">${escapeHtml(label)}</label>
      <select id="${id}" data-path="${path}">
        ${options.map(([key, description]) => `<option value="${attr(key)}" ${key === value ? 'selected' : ''}>${escapeHtml(description)}</option>`).join('')}
      </select>
    </div>
  `;
}

function wifiToggle(id, label) {
  return `<label class="choice-row"><input type="checkbox" data-path="wifi.${id}" ${state.form.wifi[id] ? 'checked' : ''}> <span>${t(label)}</span></label>`;
}

function renderWifi() {
  const wifi = state.form.wifi;
  const bands = state.wifiBands;
  return `
    <div class="choice-set">
      <label class="choice-row">
        <input type="radio" name="wifi-enabled" value="0" ${!wifi.enabled ? 'checked' : ''}>
        <span>${t('wifi.skip')}</span>
      </label>
      <label class="choice-row">
        <input type="radio" name="wifi-enabled" value="1" ${wifi.enabled ? 'checked' : ''} ${bands.length ? '' : 'disabled'}>
        <span>${t('wifi.enable')}</span>
      </label>
      ${bands.length ? '' : `<p class="hint">${t('wifi.noRadios')}</p>`}
    </div>
    ${!wifi.enabled ? '' : `
      <div class="form-grid">
        ${inputField({id:'wifi-ssid',label:t('wifi.ssid'),value:wifi.ssid,path:'wifi.ssid'})}
        ${selectField('wifi-security', t('wifi.security'), 'wifi.security', wifi.security,
          catalog.wifi.security.map(mode => [mode, t('wifi.security.' + mode)]))}
        ${inputField({id:'wifi-password',label:t('wifi.password'),value:wifi.password,path:'wifi.password',type:'password',autocomplete:'new-password'})}
        ${inputField({id:'wifi-country',label:t('wifi.country'),value:wifi.country,path:'wifi.country'})}
        ${bands.map(band => selectField('wifi-channel-' + band, t('wifi.channel.' + band), 'wifi.channel' + band,
          wifi['channel' + band], catalog.wifi.channels[band].map(channel => [channel, channel === 'auto' ? t('wifi.auto') : channel]))).join('')}
        ${bands.map(band => wifiToggle('enable' + band, 'wifi.band.' + band)).join('')}
        ${wifiToggle('hidden', 'wifi.hidden')}
        ${wifiToggle('isolate', 'wifi.isolate')}
      </div>`}
  `;
}

function renderVpn() {
  const vpn = state.form.vpn;
  return `
    <div class="choice-set">
      <label class="choice-row">
        <input type="radio" name="vpn-enabled" value="1" ${vpn.enabled ? 'checked' : ''}>
        <span>
          <span class="choice-title">${t('vpn.enable')}</span>
          <span class="choice-detail">${t('vpn.enableHint')}</span>
        </span>
      </label>
      <label class="choice-row">
        <input type="radio" name="vpn-enabled" value="0" ${!vpn.enabled ? 'checked' : ''}>
        <span>
          <span class="choice-title">${t('vpn.disable')}</span>
          <span class="choice-detail">${t('vpn.disableHint')}</span>
        </span>
      </label>
    </div>
    <div class="form-grid ${vpn.enabled ? '' : 'hidden'}">
      <div class="field full">
        <label for="vless-url">${t('vpn.link')}</label>
        <input
          id="vless-url"
          type="text"
          value="${attr(vpn.vlessUrl)}"
          data-path="vpn.vlessUrl"
          placeholder="${t('vpn.linkPlaceholder')}">
        <div class="hint">${t('vpn.linkHint')}</div>
      </div>
    </div>
  `;
}

function renderAdguard() {
  if (!state.adguardAvailable) {
    return `
      <div class="notice">
        <strong>${t('adguard.unavailable')}</strong>
        <p>${t('adguard.unavailableHint')}</p>
      </div>
    `;
  }
  return `
    <div class="choice-set">
      <label class="choice-row">
        <input type="radio" name="adguard-enabled" value="0" ${!state.form.adguard.enabled ? 'checked' : ''}>
        <span><span class="choice-title">${t('adguard.skip')}</span><span class="choice-detail">${t('adguard.skipHint')}</span></span>
      </label>
      <label class="choice-row">
        <input type="radio" name="adguard-enabled" value="1" ${state.form.adguard.enabled ? 'checked' : ''}>
        <span><span class="choice-title">${t('adguard.configure')}</span><span class="choice-detail">${t('adguard.configureHint')}</span></span>
      </label>
    </div>
    <div class="${state.form.adguard.enabled ? '' : 'hidden'}">
    <div class="filter-tools">
      <input
        id="filter-search"
        type="search"
        value="${attr(state.filterQuery)}"
        placeholder="${t('adguard.search')}"
        aria-label="${t('adguard.search')}">
      <button class="secondary" data-action="router-defaults">${t('adguard.routerDefaults')}</button>
      <button class="secondary" data-action="select-visible">${t('adguard.selectVisible')}</button>
    </div>
    <div class="hint" id="filter-selection-summary">${t('adguard.selected', { count: state.form.adguard.selectedFilterIds.length, total: state.filters.length })}</div>
    <div class="filter-list" id="filter-list">
      ${renderFilterRows()}
    </div>
    </div>
  `;
}

function renderTailscale() {
  const tailscale = state.form.tailscale;
  return `
    <div class="choice-set">
      <label class="choice-row">
        <input type="radio" name="tailscale-enabled" value="0" ${!tailscale.enabled ? 'checked' : ''}>
        <span>
          <span class="choice-title">${t('tailscale.skip')}</span>
          <span class="choice-detail">${t('tailscale.skipHint')}</span>
        </span>
      </label>
      <label class="choice-row">
        <input type="radio" name="tailscale-enabled" value="1" ${tailscale.enabled ? 'checked' : ''}>
        <span>
          <span class="choice-title">${t('tailscale.connect')}</span>
          <span class="choice-detail">${t('tailscale.connectHint')}</span>
        </span>
      </label>
    </div>
    <div class="form-grid ${tailscale.enabled ? '' : 'hidden'}">
      ${inputField({
        id: 'tailscale-url',
        label: 'Login server URL',
        value: tailscale.loginServer,
        path: 'tailscale.loginServer',
        hint: t('tailscale.serverHint'),
        autocomplete: 'url'
      })}
      ${inputField({
        id: 'tailscale-key',
        label: t('tailscale.key'),
        type: 'password',
        value: tailscale.authKey,
        path: 'tailscale.authKey',
        autocomplete: 'off'
      })}
    </div>
  `;
}

function renderReview() {
  const selected = selectedFilters();
  const tailscale = state.form.tailscale;
  const vpn = state.form.vpn;

  if (state.applied)
    return renderApplied();

  if (state.reopened)
    return `
      <div class="review">
        ${reviewRow(t('review.router'), state.router.hostname || state.router.lanIp)}
        ${reviewRow(t('account.login'), state.form.account.login)}
        ${reviewRow(t('account.password'), t('review.passwordUpdate'))}
        ${reviewRow(t('review.keys'), state.form.account.authorizedKeys.trim() ? t('review.keysReplace') : t('review.keysKeep'))}
      </div>
    `;

  return `
    <div class="review">
      ${reviewRow(t('review.router'), t('review.routerAddress', { hostname: trimInput(state.form.router.hostname), address: state.router.lanIp }))}
      ${reviewRow(t('account.login'), state.form.account.login)}
      ${reviewRow('Wi-Fi', state.form.wifi.enabled ? trimInput(state.form.wifi.ssid) : t('review.skipped'))}
      ${reviewRow(t('account.password'), state.form.account.password ? t('review.passwordSet') : t('review.missing'))}
      ${reviewRow('VPN', vpn.enabled ? (trimInput(vpn.vlessUrl).startsWith('https://') ? t('review.subscription') : t('review.vless')) : t('review.vpnDisabled'))}
      ${reviewRow('AdGuard', state.adguardAvailable && state.form.adguard.enabled
        ? selected.map(filter => filter.name).join(', ') : t('review.skipped'))}
      ${reviewRow('Tailscale', tailscale.enabled ? t('review.enabledServer', { server: tailscale.loginServer }) : t('review.skipped'))}
      ${reviewRow(t('review.secrets'), t('review.secretsHint'))}
    </div>
  `;
}

function reviewRow(label, value) {
  return `
    <div class="review-row">
      <div class="review-label">${escapeHtml(label)}</div>
      <div class="review-value">${escapeHtml(value || '-')}</div>
    </div>
  `;
}

function renderApplied() {
  const apply = state.applied;
  const preview = apply.preview || {};
  const router = preview.router || {};
  const adguardEnabled = !!preview.adguard?.enabled && !!preview.adguard?.available;
  return `
    <div class="apply-log">
      ${apply.phases.map(phase => `
        <div class="phase">
          <span class="phase-dot"></span>
          <span>${escapeHtml(t(phase))}</span>
        </div>
      `).join('')}
    </div>
    <div class="review">
      ${reviewRow(t('result.id'), apply.id)}
      ${reviewRow(t('result.appliedAt'), apply.appliedAt)}
      ${reviewRow(t('result.vpnPanel'), router.vpnUrl || '-')}
      ${reviewRow('AdGuard', adguardEnabled ? t('review.configured') : t('review.skipped'))}
    </div>
    <div class="link-row">
      <a href="${attr(router.luciUrl || '#')}" target="_blank" rel="noreferrer">LuCI</a>
      <a href="${attr(router.vpnUrl || '#')}" target="_blank" rel="noreferrer">${t('result.vpnPanel')}</a>
      ${adguardEnabled ? `<a href="${attr(router.adguardUrl || `http://${state.router.lanIp}:3000/`)}" target="_blank" rel="noreferrer">AdGuardHome</a>` : ''}
    </div>
  `;
}

function renderPanel() {
  const id = steps[state.step].id;
  if (id === 'account')
    return renderAccount();
  if (id === 'wifi')
    return renderWifi();
  if (id === 'vpn')
    return renderVpn();
  if (id === 'adguard')
    return renderAdguard();
  if (id === 'tailscale')
    return renderTailscale();
  return renderReview();
}

function renderErrors() {
  if (!state.errors.length)
    return '';
  return `
    <div class="errors">
      ${state.errors.map(error => `<div>${escapeHtml(t(error))}</div>`).join('')}
    </div>
  `;
}

function render() {
  if (state.closed) {
    app.innerHTML = `
      <div class="setup"><section class="content">
        <h1>${t('wizard.closed')}</h1>
        ${renderErrors()}
        <a href="/cgi-bin/luci/admin/system/premier-setup">${t('wizard.openInLuci')}</a>
      </section></div>
    `;
    return;
  }

  if (!state.ready) {
    app.innerHTML = `<div class="setup"><div class="content"><h1>${t('wizard.loading')}</h1></div></div>`;
    return;
  }

  const step = steps[state.step];
  const stepId = `step.${step.id}`;
  const titleId = state.applied ? 'result.title' : state.reopened
    ? (step.id === 'account' ? 'reopen.title' : 'reopen.reviewTitle') : stepId + '.title';
  app.innerHTML = `
    <section class="setup">
      <aside class="sidebar">
        <div class="brand">
          <div class="mark">OW</div>
          <div>
            <div class="brand-title">${t('wizard.brand')}</div>
            <div class="brand-subtitle">${escapeHtml(state.router.firmware)}</div>
          </div>
        </div>
        <div class="wizard-languages" aria-label="Russian / English">
          <button type="button" data-language="ru" aria-pressed="${state.language === 'ru'}">&#1056;&#1091;&#1089;&#1089;&#1082;&#1080;&#1081;</button>
          <button type="button" data-language="en" aria-pressed="${state.language === 'en'}">English</button>
        </div>
        <nav class="steps" aria-label="${t('wizard.steps')}">
          ${steps.map((item, index) => `
            <button
              class="step-button ${index < state.step ? 'done' : ''}"
              data-step="${index}"
              ${index === state.step ? 'aria-current="step"' : ''}
              ${canJumpTo(index) ? '' : 'disabled'}>
              <span class="step-dot">${index < state.step ? '' : index + 1}</span>
              <span>${t('step.' + item.id + '.label')}</span>
            </button>
          `).join('')}
        </nav>
        <div class="target">
          ${t('router.targetLan')}<br>
          <strong>http://${escapeHtml(state.router.lanIp)}</strong><br>
          ${escapeHtml(state.router.hostname)}
        </div>
      </aside>
      <section class="content">
        <header class="headline">
          <div class="eyebrow">${t(state.reopened ? 'reopen.label' : stepId + '.eyebrow')}</div>
          <h1>${t(titleId)}</h1>
          <p class="lede">${state.applied ? '' : t(state.reopened && step.id === 'account' ? 'reopen.lede' : stepId + '.lede')}</p>
        </header>
        <div class="panel">
          ${renderErrors()}
          ${renderPanel()}
        </div>
        <footer class="footer" ${state.applied ? 'hidden' : ''}>

          <div class="footer-actions">
            <button class="secondary" data-action="back" ${state.step === 0 ? 'disabled' : ''}>${t('action.back')}</button>
            ${
              state.step === steps.length - 1
                ? `<button class="primary" data-action="apply" ${state.applying || state.applied ? 'disabled' : ''}>${t(state.applying ? 'action.applying' : 'action.apply')}</button>`
                : `<button class="primary" data-action="next">${t('action.continue')}</button>`
            }
          </div>
        </footer>
      </section>
    </section>
  `;
}

function bindEvents() {
  app.addEventListener('input', event => {
    const path = event.target.dataset.path;
    if (path)
      updateNested(path, event.target.type === 'checkbox' ? event.target.checked : event.target.value);

    if (event.target.id === 'filter-search') {
      state.filterQuery = event.target.value;
      refreshAdguardFilterList();
    }
  });

  app.addEventListener('change', event => {
    if (event.target.name === 'wifi-enabled')
      setNested('wifi.enabled', event.target.value === '1');

    if (event.target.name === 'vpn-enabled')
      setNested('vpn.enabled', event.target.value === '1');

    if (event.target.name === 'adguard-enabled')
      setNested('adguard.enabled', event.target.value === '1');

    if (event.target.name === 'tailscale-enabled')
      setNested('tailscale.enabled', event.target.value === '1');

    if (event.target.dataset.filterId)
      toggleFilter(event.target.dataset.filterId, event.target.checked);
  });

  app.addEventListener('click', event => {
    const button = event.target.closest('button');
    if (!button)
      return;

    if (button.dataset.language) {
      state.language = button.dataset.language;
      setLanguage(state.language);
      render();
      app.querySelector(`[data-language="${state.language}"]`)?.focus();
      return;
    }

    if (button.dataset.step) {
      goTo(Number(button.dataset.step));
      return;
    }

    const action = button.dataset.action;
    if (action === 'next')
      nextStep();
    if (action === 'back')
      previousStep();
    if (action === 'router-defaults')
      useRouterDefaults();
    if (action === 'select-visible')
      selectVisibleFilters();
    if (action === 'apply')
      applySetup();
  });
}

async function applySetup() {
  const allErrors = steps.flatMap((_, index) => validateStep(index));
  if (allErrors.length) {
    state.errors = Array.from(new Set(allErrors));
    render();
    return;
  }

  state.applying = true;
  state.errors = [];
  render();

  try {
    const response = await fetch(apiUrl('apply'), {
      method: 'POST',
      headers: setupHeaders({ 'content-type': 'application/json' }),
      body: JSON.stringify({ ...normalizedForm(), language: state.language, catalogVersion: catalog.schema_version })
    });
    const payload = await response.json();
    if (!payload.ok) {
      if (setupToken && response.status !== 409)
        state.closed = true;
      throw new Error(payload.error || 'error.generic');
    }
    state.applied = payload.data;
    state.form.account.password = '';
    state.form.account.passwordConfirm = '';
    state.form.vpn.vlessUrl = '';
    state.form.wifi.password = '';
    state.form.tailscale.authKey = '';
  }
  catch (error) {
    state.errors = [error.message];
  }
  finally {
    state.applying = false;
    render();
  }
}

async function bootstrap() {
  bindEvents();
  setLanguage(state.language);
  render();

  const [catalogResponse, response] = await Promise.all([
    fetch('./catalog.json', { cache: 'no-store' }),
    fetch(apiUrl('bootstrap'), { cache: 'no-store', headers: setupHeaders() })
  ]);
  if (!catalogResponse.ok)
    throw new Error('error.catalog');
  catalog = await catalogResponse.json();
  if (catalog.schema_version !== 1)
    throw new Error('error.catalog');
  const payload = await response.json();
  if (!payload.ok) {
    state.closed = routerApiMode && response.status === 403;
    throw new Error(payload.error || 'error.generic');
  }
  const data = payload.data || {};
  state.reopened = data.reopened === true;
  steps = catalog.steps.filter(step => !state.reopened || step.available_on_reopen);
  if (data.language === 'ru' || data.language === 'en')
    state.language = data.language;
  setLanguage(state.language);

  state.router = data.router || state.router;
  state.form.router.hostname = state.router.hostname;
  state.form.wifi.ssid = state.router.hostname;
  state.wifiBands = (data.wifiBands || []).filter(band => band === '2g' || band === '5g');
  for (const band of state.wifiBands)
    state.form.wifi['enable' + band] = true;
  state.filters = state.reopened ? [] : catalog.adguard_filters;
  state.adguardAvailable = !!data.adguard?.available;
  state.form.account.login = data.defaults?.accountLogin || state.form.account.login;
  state.form.vpn.enabled = data.defaults?.vpnEnabled ?? state.form.vpn.enabled;
  state.form.adguard.enabled = state.adguardAvailable && !!data.defaults?.adguardEnabled;
  state.form.tailscale.enabled = data.defaults?.tailscaleEnabled ?? state.form.tailscale.enabled;
  state.form.tailscale.loginServer = data.defaults?.tailscaleLoginServer || state.form.tailscale.loginServer;
  state.form.adguard.selectedFilterIds = state.filters
    .filter(filter => filter.enabled)
    .map(filter => filter.id);
  state.ready = true;
  render();
}

bootstrap().catch(error => {
  state.closed = true;
  state.errors = [error.message];
  render();
});
