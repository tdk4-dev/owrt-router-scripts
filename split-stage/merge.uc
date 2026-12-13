'use strict';
import { readfile } from 'fs';

function check(ok) {
    if (!ok) die("Unsupported VPN baseline\n");
}
if (ARGV[0] == '--validate') {
    let validation = json(readfile(ARGV[1]));
    validation.log = { loglevel: 'warning' };
    printf('%J\n', validation);
    exit(0);
}
let config = json(readfile(ARGV[0]));
let rules = json(readfile(ARGV[1]));
let previous = ARGV[2] ? json(readfile(ARGV[2])) : null;
let direct = false, proxy = false;
for (let outbound in config.outbounds) {
    if (outbound.tag == 'direct' && outbound.protocol == 'freedom') direct = true;
    if (outbound.tag == 'proxy' && outbound.protocol == 'vless') proxy = true;
}
check(direct && proxy && length(rules.domains) && length(rules.ips));
let routes = config.routing.rules;
let last = pop(routes);
check(last.outboundTag == 'proxy' && length(last.inboundTag) == 1 &&
      last.inboundTag[0] == 'transparent-in' && !last.domain && !last.ip);
for (let field in ['ip', 'domain']) {
    if (previous) {
        let old = pop(routes);
        check(old.ruleTag == 'stage-' + field && old.outboundTag == 'direct' &&
              sprintf('%J', old[field]) == sprintf('%J', previous[field + 's']));
    }
}
for (let rule in routes) {
    check(rule.ruleTag != 'stage-domain' && rule.ruleTag != 'stage-ip');
}
for (let field in ['domain', 'ip']) {
    let rule = {type:'field', ruleTag:'stage-' + field, inboundTag:['transparent-in'],
                network:'tcp,udp', port:'1-52,54-65535', outboundTag:'direct'};
    rule[field] = rules[field + 's'];
    push(routes, rule);
}
push(routes, last);
config.routing.domainStrategy = 'IPOnDemand';
printf('%J\n', config);
