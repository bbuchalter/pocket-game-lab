#!/usr/bin/env python3
"""Static package check; does not compile Swift or establish network isolation."""
import json
import plistlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET

root=Path(__file__).resolve().parents[1]
pbx=root/'GameBox.xcodeproj/project.pbxproj'
# Parse the restricted OpenStep plist syntax emitted by our generator.
tokens=re.findall(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|[{}()=;,]|[^\s{}()=;,"]+',pbx.read_text(),re.S)
tokens=[t for t in tokens if not (t.startswith('/*') or t.startswith('//'))]
i=0
def pop():
    global i
    t=tokens[i];i+=1;return t
def expect(t):
    assert pop()==t, (i,t)
def atom(t):
    return json.loads(t) if t.startswith('"') else t
def parse():
    t=pop()
    if t=='{':
        d={}
        while tokens[i]!='}':
            k=atom(pop());expect('=');d[k]=parse();expect(';')
        expect('}');return d
    if t=='(':
        a=[]
        while tokens[i]!=')':
            a.append(parse())
            if tokens[i]==',': expect(',')
            else: assert tokens[i]==')'
        expect(')');return a
    return atom(t)
p=parse()
assert i==len(tokens), 'Trailing project tokens'
objects=p['objects']
project=objects[p['rootObject']]
assert project['isa']=='PBXProject'
targets=[objects[t] for t in project['targets']]
assert {t['name'] for t in targets}=={'GameBox','GameBoxTests'}
files={}
def visit(gid,path):
    g=objects[gid]
    here=path/g.get('path','')
    for cid in g['children']:
        c=objects[cid]
        if c['isa']=='PBXGroup':visit(cid,here)
        elif c.get('sourceTree')=='<group>':
            file=here/c['path'];assert file.exists(),file
            files[cid]=file
visit(project['mainGroup'],root)
built=set()
res=set()
for target in targets:
    for phaseid in target['buildPhases']:
        phase=objects[phaseid]
        for bid in phase['files']:
            f=files[objects[bid]['fileRef']]
            if phase['isa']=='PBXSourcesBuildPhase':built.add(f)
            if phase['isa']=='PBXResourcesBuildPhase':res.add(f)
assert built==set((root/'GameBox').glob('*.swift'))|set((root/'GameBoxTests').glob('*.swift'))
assert res=={root/'GameBox/Resources/Demo',root/'GameBox/Resources/LocalHTML-Diagnostic.html',root/'GameBox/Resources/GameBox-Security-Diagnostic.html'}
scheme=ET.parse(root/'GameBox.xcodeproj/xcshareddata/xcschemes/GameBox.xcscheme')
assert all(r.attrib['BlueprintIdentifier'] in project['targets'] for r in scheme.findall('.//BuildableReference'))
plist=plistlib.loads((root/'GameBox/Info.plist').read_bytes())
assert plist["WKAppBoundDomains"]==["gamebox:","gamebox.invalid"]
assert "NSAppTransportSecurity" not in plist
assert "CFBundleURLTypes" not in plist
assert plist.get("NSLocalNetworkUsageDescription")
assert plist["NSBonjourServices"] == ["_pgl-near-v2._tcp"]
assert "NSCameraUsageDescription" not in plist and "NSMicrophoneUsageDescription" not in plist
native='\n'.join(f.read_text() for f in (root/'GameBox').glob('*.swift'))
assert 'URLSession(' not in native and 'UIApplication.shared.open' not in native
session=(root/'GameBox/GameSession.swift').read_text()
for text in ('limitsNavigationsToAppBoundDomains = true','content.add(rules)','store.proxyConfigurations = [proxyConfig]','configuration.setURLSchemeHandler','handler.activateGameResources()','handler?.revoke()','preflightPassed'):
    assert text in session,text
assert session.index('store.proxyConfigurations = [proxyConfig]') < session.index('view.load(URLRequest(url: preflight')
assert session.index('handler.activateGameResources()') < session.index('webView.load(URLRequest(url: entry')
for text in ('requiredInterfaceType = .wifi', 'sec_protocol_options_add_pre_shared_key',
             'message.frameInfo.isMainFrame', 'length <= maximumBytes'):
    assert text in session, text
proxy=(root/'GameBox/DenyProxy.swift').read_text()
assert 'config.allowFailover = false' in proxy and 'requiredInterfaceType = .loopback' in proxy and 'connection.cancel()' in proxy
assert 'NWConnection(' not in proxy
print(f'PASS: OpenStep Xcode project parsed; {len(objects)} objects, {len(built)} Swift source references, {len(res)} bundled resources; scheme and plist consistent.')
print('PASS: static checks for baseline network boundaries and startup ordering.')
node=shutil.which('node')
if node:
    scripts=[]
    for html in [*(root/'GameBox/Resources').rglob('*.html'), *(root/'Examples').glob('*.html')]:
        scripts.extend((str(html.relative_to(root)), x) for x in re.findall(r'<script(?:\s[^>]*)?>(.*?)</script>',html.read_text(),re.S|re.I) if x.strip())
    scripts.extend((str(p.relative_to(root)),p.read_text()) for p in (root/'GameBox/Resources').rglob('*.js'))
    scripts.append(('document-start hardening',re.search(r'private static let hardeningScript = #"""(.*?)"""#',session,re.S).group(1)))
    with tempfile.TemporaryDirectory() as d:
        for j,(label,script) in enumerate(scripts):
            f=Path(d)/f'script-{j}.js';f.write_text(script)
            subprocess.run([node,'--check',str(f)],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            print('PASS JavaScript syntax:',label)
else: print('SKIP: node not installed; embedded JavaScript syntax not checked.')
print('NOTE: No iOS Swift compilation, XCTest execution, or network isolation validation was performed by this script.')
