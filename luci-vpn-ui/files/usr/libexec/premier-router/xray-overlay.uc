#!/usr/bin/ucode
'use strict';

import { readfile, writefile } from 'fs';

function fail(message) {
	print({ ok: false, error: message }, '\n');
	exit(1);
}

function load_json(path) {
	let content = readfile(path);

	if (content == null)
		fail('unable to read Xray configuration');

	try {
		return json(content);
	}
	catch (e) {
		fail('Xray configuration is not valid JSON');
	}
}

function is_string_array(value) {
	if (type(value) != 'array')
		return false;

	for (let item in value)
		if (type(item) != 'string')
			return false;

	return true;
}

function eligible_rule(rule, key) {
	if (type(rule) != 'object' || rule.type != 'field' ||
	    rule.outboundTag != 'direct' || !is_string_array(rule[key]))
		return false;

	for (let name in rule)
		if (name != 'type' && name != 'outboundTag' && name != key)
			return false;

	return true;
}

const stream_fields = [
	'network', 'security', 'realitySettings', 'tlsSettings', 'tcpSettings',
	'rawSettings', 'xhttpSettings', 'wsSettings'
];

function supported_stream(stream) {
	let network = stream?.network;
	let security = stream?.security;

	if (security == 'reality' && type(stream.realitySettings) != 'object')
		return false;
	if (security == 'tls' && type(stream.tlsSettings) != 'object')
		return false;
	if (network == 'tcp' || network == 'raw')
		return security == 'reality';
	if (network == 'ws')
		return security == 'tls' && type(stream.wsSettings) == 'object';
	if (network == 'xhttp')
		return (security == 'reality' && stream.xhttpSettings?.mode == 'stream-one') ||
		       (security == 'tls' && stream.xhttpSettings?.mode == 'packet-up');

	return false;
}

function single_vless_server(outbound) {
	let vnext = outbound?.settings?.vnext;
	let users = type(vnext) == 'array' && length(vnext) == 1 ? vnext[0]?.users : null;

	if (outbound?.protocol != 'vless' || type(vnext) != 'array' || length(vnext) != 1 ||
	    type(vnext[0]) != 'object' || type(users) != 'array' || length(users) != 1 ||
	    type(users[0]) != 'object' || !supported_stream(outbound.streamSettings))
		fail('proxy VLESS outbound is outside the supported single-server transport layout');

	return vnext[0];
}

function inspect_proxy(config) {
	let outbounds = config?.outbounds;
	let matches = [];

	if (type(outbounds) != 'array')
		fail('Xray outbounds is missing or is not an array');

	for (let i = 0; i < length(outbounds); i++) {
		let outbound = outbounds[i];
		if (type(outbound) == 'object' && outbound.tag == 'proxy' &&
		    outbound.protocol == 'vless')
			push(matches, i);
	}

	if (length(matches) != 1)
		fail(sprintf('expected exactly one proxy VLESS outbound, found %d', length(matches)));

	single_vless_server(outbounds[matches[0]]);
	return matches[0];
}

function read_profile(outbound) {
	let server = single_vless_server(outbound);
	let user = server.users[0];
	let stream = outbound.streamSettings;
	let security = stream[stream.security + 'Settings'];
	let transport = stream[stream.network + 'Settings'];

	if (user.encryption != 'none')
		fail('unsupported encryption for current VLESS profile');
	if (stream.security == 'tls' && (security.allowInsecure || security.verifyPeerCertByName ||
	    (security.pinnedPeerCertificateChainSha256 &&
	     (!security.pinnedPeerCertSha256 || length(security.pinnedPeerCertificateChainSha256) != 1 ||
	      security.pinnedPeerCertificateChainSha256[0] != 'requires-pcs')) ||
	    security.pinnedPeerCertificatePublicKeySha256 ||
	    security.serverNameToVerify))
		fail('unsupported TLS verification settings for current VLESS profile');
	if (security.alpn != null && !is_string_array(security.alpn))
		fail('invalid ALPN for current VLESS profile');

	return {
		HOST: server.address, PORT: server.port, UUID: user.id, FLOW: user.flow || '',
		NETWORK: stream.network == 'raw' ? 'tcp' : stream.network, SECURITY: stream.security,
		PUBLIC_KEY: security.password || security.publicKey || '', SHORT_ID: security.shortId || '',
		SNI: security.serverName || '', FINGERPRINT: security.fingerprint || '', SPIDERX: security.spiderX || '',
		PATH: transport?.path || '', HTTP_HOST: transport?.host || transport?.headers?.Host || '',
		XHTTP_MODE: stream.xhttpSettings?.mode || '',
		ALPN: join(',', security.alpn || []), CERT_PIN: security.pinnedPeerCertSha256 || ''
	};
}

function inspect(config) {
	let rules = config?.routing?.rules;
	let domains = [];
	let ips = [];
	let warnings = [];
	let outbound_index = inspect_proxy(config);

	if (type(rules) != 'array')
		fail('Xray routing.rules is missing or is not an array');

	for (let i = 0; i < length(rules); i++) {
		if (eligible_rule(rules[i], 'domain'))
			push(domains, i);
		if (eligible_rule(rules[i], 'ip'))
			push(ips, i);
	}

	if (length(domains) != 1)
		fail(sprintf('expected exactly one isolated direct domain array, found %d', length(domains)));
	if (length(ips) != 1)
		fail(sprintf('expected exactly one isolated direct IP array, found %d', length(ips)));
	if (domains[0] == ips[0])
		fail('domain and IP selectors unexpectedly resolve to the same rule');

	if (config?.routing?.domainStrategy == 'AsIs')
		push(warnings, 'routing.domainStrategy AsIs will be preserved');

	return {
		ok: true,
		capability: config.outbounds[outbound_index].streamSettings.network == 'tcp'
			? 'single-server-reality-tcp-v1' : 'single-server-vless-v1',
		proxy_outbound_index: outbound_index,
		domain_rule_index: domains[0],
		ip_rule_index: ips[0],
		domain_count: length(rules[domains[0]].domain),
		ip_count: length(rules[ips[0]].ip),
		warnings: warnings
	};
}

function load_profile(path) {
	let profile = load_json(path);
	let server = single_vless_server(profile?.outbound);

	if (type(server.address) != 'string' || !length(server.address) ||
	    type(server.users[0].id) != 'string' || !length(server.users[0].id) ||
	    type(server.port) != 'int' || server.port < 1 || server.port > 65535 ||
	    type(profile.old_vps_ip) != 'string' || !length(profile.old_vps_ip) ||
	    type(profile.new_vps_ip) != 'string' || !length(profile.new_vps_ip))
		fail('invalid adopted VLESS profile input');

	return profile;
}

function patch_profile(candidate, details, profile) {
	let outbound_index = details.proxy_outbound_index;
	let outbound = candidate.outbounds[outbound_index];
	let server = outbound.settings.vnext[0];
	let user = server.users[0];
	let stream = outbound.streamSettings;
	let wanted = profile.outbound;
	let wanted_server = wanted.settings.vnext[0];
	let wanted_stream = wanted.streamSettings;
	let endpoint_match = profile.old_vps_ip + '/32';
	let replacement = profile.new_vps_ip + '/32';
	let endpoint_rule = -1;

	for (let i = 0; i < length(candidate.routing.rules); i++) {
		let rule = candidate.routing.rules[i];
		if (rule?.ruleTag != 'premier-router-endpoint')
			continue;
		if (endpoint_rule >= 0 || rule.type != 'field' || rule.outboundTag != 'direct' ||
		    type(rule.ip) != 'array' || length(rule.ip) != 1 || rule.ip[0] != endpoint_match ||
		    length(keys(rule)) != 4)
			fail('invalid or ambiguous owner-declared Premier endpoint bypass');
		endpoint_rule = i;
	}

	if (endpoint_match != replacement && endpoint_rule < 0)
		fail('adopted endpoint change requires an owner-declared premier-router-endpoint bypass');

	server.address = wanted_server.address;
	server.port = wanted_server.port;
	user.id = wanted_server.users[0].id;
	user.encryption = 'none';
	if (length(wanted_server.users[0].flow))
		user.flow = wanted_server.users[0].flow;
	else
		delete user.flow;

	// Preserve existing RAW transport options when selecting another TCP profile.
	if (wanted_stream.network == 'tcp' && (stream.network == 'tcp' || stream.network == 'raw')) {
		wanted_stream.network = stream.network;
		if (exists(stream, 'tcpSettings'))
			wanted_stream.tcpSettings = stream.tcpSettings;
		else
			delete wanted_stream.tcpSettings;
		if (exists(stream, 'rawSettings'))
			wanted_stream.rawSettings = stream.rawSettings;
	}
	if (stream.security == 'reality' && wanted_stream.security == 'reality') {
		let reality = stream.realitySettings;
		for (let key in wanted_stream.realitySettings)
			reality[key] = wanted_stream.realitySettings[key];
		// Xray can prefer this alias over publicKey.
		delete reality.password;
		wanted_stream.realitySettings = reality;
	}
	for (let key in stream_fields) {
		if (exists(wanted_stream, key))
			stream[key] = wanted_stream[key];
		else
			delete stream[key];
	}
	if (endpoint_rule >= 0)
		candidate.routing.rules[endpoint_rule].ip[0] = replacement;

	return {
		outbound_index: outbound_index,
		endpoint_rule_index: endpoint_rule
	};
}

function read_list(path) {
	let content = readfile(path);
	let values = [];
	let seen = {};

	if (content == null)
		fail('unable to read a normalized managed rule list');

	for (let line in split(content, /\n/)) {
		line = trim(line);
		if (!length(line) || substr(line, 0, 1) == '#')
			continue;
		if (!exists(seen, line)) {
			seen[line] = true;
			push(values, line);
		}
	}

	return values;
}

function patch_rules(candidate, details, domain_input, ip_input) {
	candidate.routing.rules[details.domain_rule_index].domain = read_list(domain_input);
	candidate.routing.rules[details.ip_rule_index].ip = read_list(ip_input);
}

function deep_equal_except(a, b, path, excluded) {
	if (exists(excluded, path))
		return true;
	if (type(a) != type(b))
		return false;

	if (type(a) == 'array') {
		if (length(a) != length(b))
			return false;
		for (let i = 0; i < length(a); i++)
			if (!deep_equal_except(a[i], b[i], sprintf('%s[%d]', path, i), excluded))
				return false;
		return true;
	}

	if (type(a) == 'object') {
		let acount = 0;
		let bcount = 0;
		for (let key in a) {
			let child_path = path + '.' + key;
			if (exists(excluded, child_path))
				continue;
			acount++;
			if (!exists(b, key) ||
			    !deep_equal_except(a[key], b[key], child_path, excluded))
				return false;
		}
		for (let key in b)
			if (!exists(excluded, path + '.' + key))
				bcount++;
		return acount == bcount;
	}

	return a === b;
}

let command = ARGV[0];
let config_path = ARGV[1];

if (!command || !config_path)
	fail('usage: xray-overlay.uc inspect|read-profile|extract|patch CONFIG ...');

let source = load_json(config_path);
if (command == 'read-profile') {
	print(read_profile(source.outbounds[inspect_proxy(source)]), '\n');
	exit(0);
}

let details = inspect(source);

if (command == 'inspect') {
	print(details, '\n');
	exit(0);
}

if (command == 'extract') {
	let domain_index = +ARGV[2];
	let ip_index = +ARGV[3];
	let domain_output = ARGV[4];
	let ip_output = ARGV[5];

	if (domain_index != details.domain_rule_index || ip_index != details.ip_rule_index)
		fail('adopted selectors no longer identify the unique managed arrays');

	if (writefile(domain_output, join('\n', source.routing.rules[domain_index].domain) + '\n') == null ||
	    writefile(ip_output, join('\n', source.routing.rules[ip_index].ip) + '\n') == null)
		fail('unable to export adopted rule arrays');

	print(details, '\n');
	exit(0);
}

if (command == 'patch' || command == 'patch-profile') {
	let domain_index = +ARGV[2];
	let ip_index = +ARGV[3];
	let domain_input = ARGV[4];
	let ip_input = ARGV[5];
	let output = ARGV[6];

	if (domain_index != details.domain_rule_index || ip_index != details.ip_rule_index)
		fail('adopted selectors no longer identify the unique managed arrays');

	let candidate = json(readfile(config_path));
	patch_rules(candidate, details, domain_input, ip_input);

	let excluded = {};
	excluded[sprintf('$.routing.rules[%d].domain', domain_index)] = true;
	excluded[sprintf('$.routing.rules[%d].ip', ip_index)] = true;
	let profile_details = null;
	if (command == 'patch-profile') {
		let profile = load_profile(ARGV[7]);
		profile_details = patch_profile(candidate, details, profile);
		excluded[sprintf('$.outbounds[%d].settings.vnext[0].address', profile_details.outbound_index)] = true;
		excluded[sprintf('$.outbounds[%d].settings.vnext[0].port', profile_details.outbound_index)] = true;
		excluded[sprintf('$.outbounds[%d].settings.vnext[0].users[0]', profile_details.outbound_index)] = true;
		for (let key in stream_fields)
			excluded[sprintf('$.outbounds[%d].streamSettings.%s', profile_details.outbound_index, key)] = true;
		if (profile_details.endpoint_rule_index >= 0)
			excluded[sprintf('$.routing.rules[%d].ip[0]', profile_details.endpoint_rule_index)] = true;
	}
	if (!deep_equal_except(source, candidate, '$', excluded))
		fail('non-managed Xray JSON semantics changed');

	if (writefile(output, candidate) == null)
		fail('unable to write the Xray candidate configuration');

	print({
		ok: true,
		non_managed_semantics_unchanged: true,
		profile_updated: command == 'patch-profile',
		domain_rule_index: domain_index,
		ip_rule_index: ip_index,
		domain_count: length(candidate.routing.rules[domain_index].domain),
		ip_count: length(candidate.routing.rules[ip_index].ip)
	}, '\n');
	exit(0);
}

fail('unknown structural overlay command');
