"""Offline template for a DEDICATED empty RouterOS station with wifi1 and wifi2. Never connects to a router."""
from pathlib import Path
import os,secrets,string,sys
os.umask(0o077)
def key():
    return ''.join(secrets.choice(string.ascii_letters+string.digits) for _ in range(24))
admin,owner=key(),key()
lines=[
'# Requires local console, preinstalled gpx-tls certificate, country, clock, admin and no production interfaces.',
':if ([:len [/interface bridge find]] > 0) do={ :error "Expected empty station" }',
':if ([:len [/ip firewall filter find]] > 0) do={ :error "Review existing firewall" }',
':if ([:len [/interface wifi find]] != 2) do={ :error "Expected wifi1 and wifi2" }',
':if ([:len [/certificate find where name="gpx-tls"]] != 1) do={ :error "Missing certificate" }',
'/system clock set time-zone-autodetect=no time-zone-name=Asia/Taipei',
'/interface bridge add name=gpx-br vlan-filtering=yes frame-types=admit-only-vlan-tagged',
'/interface list add name=gpx-zones',
'/ip firewall filter add chain=forward action=drop comment=GPX-DENY',
'/ipv6 settings set disable-ipv6=yes',
'/ip neighbor discovery-settings set discover-interface-list=none',
'/tool mac-server set allowed-interface-list=none',
'/tool mac-server mac-winbox set allowed-interface-list=none',
'/tool mac-server ping set enabled=no',
'/ip firewall filter add chain=input in-interface-list=gpx-zones protocol=udp dst-port=67 action=accept',
'/ip firewall filter add chain=input in-interface-list=gpx-zones protocol=icmp action=accept',
'/interface wifi set wifi1,wifi2 disabled=yes',
'/interface wifi security multi-passphrase add group=gpx vlan-id=101 passphrase="'+owner+'" comment=GPX-OWNER',
'/interface wifi security add name=gpx-sec authentication-types=wpa2-psk multi-passphrase-group=gpx',
'/interface wifi set wifi1,wifi2 configuration.mode=ap configuration.ssid=GPX-FIELD security=gpx-sec',
]
for radio in ('wifi1','wifi2'):
    lines.append('/interface bridge port add bridge=gpx-br interface='+radio+' ingress-filtering=yes frame-types=admit-only-vlan-tagged')
for i in range(1,7):
    n=f'gpx{i}'
    ip=f'10.77.{i}.'
    lines.extend([
        f'/interface bridge vlan add bridge=gpx-br tagged=gpx-br,wifi1,wifi2 vlan-ids={100+i}',
        f'/interface vlan add interface=gpx-br name={n} vlan-id={100+i}',
        f'/interface list member add interface={n} list=gpx-zones',
        f'/ip address add address={ip}1/24 interface={n}',
        f'/ip pool add name={n} ranges={ip}20-{ip}199',
        f'/ip dhcp-server add name={n} interface={n} address-pool={n} lease-time=10m disabled=no',
        f'/ip dhcp-server network add address={ip}0/24 gateway={ip}1',
    ])
lines.extend([
'/ip firewall filter add chain=input in-interface=gpx1 protocol=tcp dst-port=443 action=accept',
'/ip firewall filter add chain=input in-interface-list=gpx-zones action=drop',
'/ip service set www disabled=yes',
'/ip service set www-ssl certificate=gpx-tls address=10.77.1.0/24 disabled=no port=443',
'/user group add name=gpx-operators policy=read,write,api,rest-api',
'/user add name=gpx-api group=gpx-operators address=10.77.1.0/24 password="'+admin+'"',
'# Review before enabling radios with /interface wifi enable wifi1,wifi2',
])
if "--test-key" in sys.argv:
    lines.append('/interface wifi security multi-passphrase add group=gpx vlan-id=102 passphrase="'+key()+'" comment=GPX-TEST')
with Path("station-private.rsc").open("x") as f: f.write("\n".join(lines)+"\n")
print("Created private file. Keep offline. Review on a dedicated test station only.")
