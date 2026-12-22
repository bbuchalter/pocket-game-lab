#!/usr/bin/env python3
"""Regenerate the minimal dependency-free Xcode project deterministically."""
import hashlib
from pathlib import Path
from xml.etree import ElementTree as ET

root = Path(__file__).resolve().parents[1]
project = root / 'GameBox.xcodeproj'
project.mkdir(exist_ok=True)
scheme_path = project / 'xcshareddata' / 'xcschemes'
scheme_path.mkdir(parents=True, exist_ok=True)
objects = {}

def oid(key):
    return hashlib.sha256(("GameBox/"+key).encode()).hexdigest()[:24].upper()

def q(s):
    return '"' + str(s).replace('\\', '\\\\').replace('"', '\\"') + '"'

def ref(name):
    return oid(name)

def arr(*values):
    return '(' + ', '.join(values) + (',' if values else '') + ')'

def put(key, isa, **attrs):
    assert key not in objects
    objects[key] = (isa, attrs)
    return ref(key)

app_sources = sorted((root/'GameBox').glob('*.swift'))
test_sources = sorted((root/'GameBoxTests').glob('*.swift'))
app_source_build, test_source_build, resource_build = [], [], []
app_refs, test_refs, resource_refs = [], [], []

for file in app_sources:
    stem = 'file-app-'+file.name
    app_refs.append(put(stem, 'PBXFileReference', lastKnownFileType='sourcecode.swift', path=q(file.name), sourceTree=q('<group>')))
    app_source_build.append(put('build-app-'+file.name, 'PBXBuildFile', fileRef=ref(stem)))
for file in test_sources:
    stem = 'file-test-'+file.name
    test_refs.append(put(stem, 'PBXFileReference', lastKnownFileType='sourcecode.swift', path=q(file.name), sourceTree=q('<group>')))
    test_source_build.append(put('build-test-'+file.name, 'PBXBuildFile', fileRef=ref(stem)))
for name, kind in [('Demo', 'folder'),('LocalHTML-Diagnostic.html','text.html'),('GameBox-Security-Diagnostic.html','text.html')]:
    stem = 'resource-'+name
    resource_refs.append(put(stem, 'PBXFileReference', lastKnownFileType=kind, path=q(name), sourceTree=q('<group>')))
    resource_build.append(put('build-resource-'+name, 'PBXBuildFile', fileRef=ref(stem)))
plist = put('plist','PBXFileReference',lastKnownFileType='text.plist.xml',path=q('Info.plist'),sourceTree=q('<group>'))
resource_group = put('resources','PBXGroup',children=arr(*resource_refs),path=q('Resources'),sourceTree=q('<group>'))
app_group = put('group-app','PBXGroup',children=arr(*app_refs,plist,resource_group),path=q('GameBox'),sourceTree=q('<group>'))
test_group = put('group-test','PBXGroup',children=arr(*test_refs),path=q('GameBoxTests'),sourceTree=q('<group>'))
app_product = put('app-product','PBXFileReference',explicitFileType='wrapper.application',includeInIndex='0',path=q('GameBox.app'),sourceTree='BUILT_PRODUCTS_DIR')
test_product = put('test-product','PBXFileReference',explicitFileType='wrapper.cfbundle',includeInIndex='0',path=q('GameBoxTests.xctest'),sourceTree='BUILT_PRODUCTS_DIR')
products = put('products','PBXGroup',children=arr(app_product,test_product),name='Products',sourceTree=q('<group>'))
main = put('main','PBXGroup',children=arr(app_group,test_group,products),sourceTree=q('<group>'))
def phase(key, kind, files):
    return put(key,kind,buildActionMask='2147483647',files=arr(*files),runOnlyForDeploymentPostprocessing='0')
app_phases = [phase('app-sources','PBXSourcesBuildPhase',app_source_build),phase('app-frameworks','PBXFrameworksBuildPhase',[]),phase('app-resources','PBXResourcesBuildPhase',resource_build)]
test_phases = [phase('test-sources','PBXSourcesBuildPhase',test_source_build),phase('test-frameworks','PBXFrameworksBuildPhase',[]),phase('test-resources','PBXResourcesBuildPhase',[])]

def settings(d):
    return '{\n' + ''.join(f'\t\t\t\t{k} = {v};\n' for k,v in sorted(d.items())) + '\t\t\t}'
def cfg(kind, mode, build_settings):
    return put(kind+'-'+mode,'XCBuildConfiguration',buildSettings=settings(build_settings),name=mode)
project_configs=[]; app_configs=[]; test_configs=[]
for mode in ['Debug','Release']:
    common={
        'ALWAYS_SEARCH_USER_PATHS':'NO',
        'CLANG_ENABLE_MODULES':'YES',
        'CLANG_ENABLE_OBJC_ARC':'YES',
        'IPHONEOS_DEPLOYMENT_TARGET':'17.0',
        'SDKROOT':'iphoneos',
        'SWIFT_VERSION':'5.0',
        'TARGETED_DEVICE_FAMILY':q('1,2'),
        'ENABLE_USER_SCRIPT_SANDBOXING':'YES',
        'SWIFT_STRICT_CONCURRENCY':'minimal',
        'DEBUG_INFORMATION_FORMAT':'dwarf' if mode=='Debug' else q('dwarf-with-dsym'),
        'SWIFT_OPTIMIZATION_LEVEL':q('-Onone' if mode=='Debug' else '-O'),
        'ENABLE_TESTABILITY':'YES' if mode=='Debug' else 'NO'
    }
    project_configs.append(cfg('project',mode,common))
    app_configs.append(cfg('app',mode,{
        'CODE_SIGN_STYLE':'Automatic',
        'CURRENT_PROJECT_VERSION':'1',
        'MARKETING_VERSION':'0.1',
        'PRODUCT_BUNDLE_IDENTIFIER':'dev.buchalter.pocketgamelab',
        'PRODUCT_NAME':q('$(TARGET_NAME)'),
        'INFOPLIST_FILE':q('GameBox/Info.plist'),
        'GENERATE_INFOPLIST_FILE':'NO',
        'LD_RUNPATH_SEARCH_PATHS':q('$(inherited) @executable_path/Frameworks'),
        'SUPPORTED_PLATFORMS':q('iphoneos iphonesimulator'),
        'SUPPORTS_MACCATALYST':'NO',
        'SWIFT_EMIT_LOC_STRINGS':'YES'
    }))
    test_configs.append(cfg('test',mode,{
        'CODE_SIGN_STYLE':'Automatic',
        'GENERATE_INFOPLIST_FILE':'YES',
        'PRODUCT_BUNDLE_IDENTIFIER':'dev.buchalter.gamebox.tests',
        'PRODUCT_NAME':q('$(TARGET_NAME)'),
        'BUNDLE_LOADER':q('$(TEST_HOST)'),
        'TEST_HOST':q('$(BUILT_PRODUCTS_DIR)/GameBox.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/GameBox'),
        'LD_RUNPATH_SEARCH_PATHS':q('$(inherited) @executable_path/Frameworks @loader_path/Frameworks'),
        'SUPPORTED_PLATFORMS':q('iphoneos iphonesimulator'),
        'SKIP_INSTALL':'YES'
    }))
def cfglist(key,configs):
    return put(key,'XCConfigurationList',buildConfigurations=arr(*configs),defaultConfigurationIsVisible='0',defaultConfigurationName='Release')
project_cfg = cfglist('project-cfg',project_configs)
app_cfg = cfglist('app-cfg',app_configs)
test_cfg = cfglist('test-cfg',test_configs)
container = put('app-proxy','PBXContainerItemProxy',containerPortal=ref('project'),proxyType='1',remoteGlobalIDString=ref('app-target'),remoteInfo='GameBox')
dep = put('app-dependency','PBXTargetDependency',target=ref('app-target'),targetProxy=container)
app_target = put('app-target','PBXNativeTarget',buildConfigurationList=app_cfg,buildPhases=arr(*app_phases),buildRules=arr(),dependencies=arr(),name='GameBox',productName='GameBox',productReference=app_product,productType=q('com.apple.product-type.application'))
test_target = put('test-target','PBXNativeTarget',buildConfigurationList=test_cfg,buildPhases=arr(*test_phases),buildRules=arr(),dependencies=arr(dep),name='GameBoxTests',productName='GameBoxTests',productReference=test_product,productType=q('com.apple.product-type.bundle.unit-test'))
put('project','PBXProject',attributes='{ LastUpgradeCheck = 1600; TargetAttributes = { '+app_target+' = { CreatedOnToolsVersion = 16.0; }; '+test_target+' = { CreatedOnToolsVersion = 16.0; TestTargetID = '+app_target+'; }; }; }',buildConfigurationList=project_cfg,compatibilityVersion=q('Xcode 14.0'),developmentRegion='en',hasScannedForEncodings='0',knownRegions=arr('en','Base'),mainGroup=main,productRefGroup=products,projectDirPath=q(''),projectRoot=q(''),targets=arr(app_target,test_target))
out=['// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 56;\n\tobjects = {\n']
for key,(isa,attrs) in sorted(objects.items(),key=lambda kv:(kv[1][0],kv[0])):
    out.append(f'\t\t{ref(key)} /* {key} */ = {{\n\t\t\tisa = {isa};\n')
    out.extend(f'\t\t\t{name} = {value};\n' for name,value in attrs.items())
    out.append('\t\t};\n')
out.append(f'\t}};\n\trootObject = {ref("project")};\n}}\n')
(project/'project.pbxproj').write_text(''.join(out))
# Shared scheme is visible when the project is opened or xcodebuild runs.
scheme=f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="GameBox.app" BlueprintName="GameBox" ReferencedContainer="container:GameBox.xcodeproj"/>
      </BuildActionEntry>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_target}" BuildableName="GameBoxTests.xctest" BlueprintName="GameBoxTests" ReferencedContainer="container:GameBox.xcodeproj"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
    <Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_target}" BuildableName="GameBoxTests.xctest" BlueprintName="GameBoxTests" ReferencedContainer="container:GameBox.xcodeproj"/></TestableReference></Testables>
  </TestAction>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="NO">
    <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="GameBox.app" BlueprintName="GameBox" ReferencedContainer="container:GameBox.xcodeproj"/></BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
    <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="GameBox.app" BlueprintName="GameBox" ReferencedContainer="container:GameBox.xcodeproj"/></BuildableProductRunnable>
  </ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
ET.fromstring(scheme)
(scheme_path/'GameBox.xcscheme').write_text(scheme)
print(f"Generated Xcode project: {len(objects)} objects, {len(app_sources)} app Swift files, {len(test_sources)} test Swift files.")
