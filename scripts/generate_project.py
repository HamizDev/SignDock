#!/usr/bin/env python3
"""Deterministic Xcode project generation. No third-party Python dependencies."""
import hashlib
import json
from pathlib import Path
import plistlib
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
objects = {}
class Ref(str):
    pass

def identifier(name):
    return Ref(hashlib.sha1(name.encode()).hexdigest()[:24].upper())

def obj(key, **values):
    ref = identifier(key)
    objects[ref] = values
    return ref

def serialize(value, indent=0):
    if isinstance(value, Ref):
        return value
    if isinstance(value, dict):
        return '{\n' + ''.join(' ' * (indent + 2) + json.dumps(str(k)) + ' = ' + serialize(v, indent + 2) + ';\n' for k,v in value.items()) + ' ' * indent + '}'
    if isinstance(value, list):
        return '(' + ', '.join(serialize(v, indent) for v in value) + (',' if value else '') + ')'
    return json.dumps(str(value), ensure_ascii=False)

main_id = identifier('project')
app_id = identifier('target.app')
widget_id = identifier('target.widget')
tests_id = identifier('target.tests')
uitests_id = identifier('target.uitests')

allrefs = {}
def file(path, filetype):
    if path in allrefs:
        return allrefs[path]
    allrefs[path] = obj('file:' + path, isa='PBXFileReference', lastKnownFileType=filetype, path=path, sourceTree='<group>')
    return allrefs[path]

def buildfile(path, filetype, target):
    return obj('build:' + target + ':' + path, isa='PBXBuildFile', fileRef=file(path, filetype))

def phase(key, isa, files, **extras):
    return obj('phase:' + key, isa=isa, buildActionMask='2147483647', files=files, runOnlyForDeploymentPostprocessing='0', **extras)

def configurations(key, settings, debugextra=None):
    configs=[]
    for mode in ('Debug','Release'):
        config = dict(settings)
        if mode == 'Debug':
            config.update(debugextra or {})
        configs.append(obj('config:' + key + ':' + mode, isa='XCBuildConfiguration', name=mode, buildSettings=config))
    return obj('configs:' + key, isa='XCConfigurationList', buildConfigurations=configs, defaultConfigurationIsVisible='0', defaultConfigurationName='Release')

def dependency(name, target):
    proxy=obj('proxy:'+name, isa='PBXContainerItemProxy', containerPortal=main_id, proxyType='1', remoteGlobalIDString=target, remoteInfo=name)
    return obj('dependency:'+name, isa='PBXTargetDependency', target=target, targetProxy=proxy)

zip_package=obj('package:zip',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/weichsel/ZIPFoundation.git',requirement={'kind':'exactVersion','version':'0.9.20'})
zstd_package=obj('package:zstd',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/facebook/zstd.git',requirement={'kind':'exactVersion','version':'1.5.7'})
rork_package=obj('package:rork',isa='XCLocalSwiftPackageReference',relativePath='Vendor/rork-sign')
zip_product=obj('product:ZIPFoundation',isa='XCSwiftPackageProductDependency',package=zip_package,productName='ZIPFoundation')
zstd_product=obj('product:libzstd',isa='XCSwiftPackageProductDependency',package=zstd_package,productName='libzstd')
rork_product=obj('product:RorkSign',isa='XCSwiftPackageProductDependency',package=rork_package,productName='RorkSign')

def framework(name,product,target):
    return obj('framework:'+target+':'+name,isa='PBXBuildFile',productRef=product)

app_files = sorted(str(p.relative_to(ROOT)) for p in (ROOT/'SignDock').rglob('*.swift')) + ['Shared/SigningActivity.swift']
widget_files = ['Shared/SigningActivity.swift','SignDockWidgets/SignDockWidgets.swift']
test_files = sorted(str(p.relative_to(ROOT)) for p in (ROOT/'Tests').glob('*.swift'))
uitest_files = sorted(str(p.relative_to(ROOT)) for p in (ROOT/'UITests').glob('*.swift'))
app_sources=phase('app.sources','PBXSourcesBuildPhase',[buildfile(p,'sourcecode.swift','app') for p in app_files])
widget_sources=phase('widget.sources','PBXSourcesBuildPhase',[buildfile(p,'sourcecode.swift','widget') for p in widget_files])
test_sources=phase('tests.sources','PBXSourcesBuildPhase',[buildfile(p,'sourcecode.swift','tests') for p in test_files])
uitest_sources=phase('uitests.sources','PBXSourcesBuildPhase',[buildfile(p,'sourcecode.swift','uitests') for p in uitest_files])
app_resources=[buildfile('SignDock/Assets.xcassets','folder.assetcatalog','app'),buildfile('SignDock/ThirdPartyNotices.txt','text','app')]
for table,translations in [('Localizable.strings',['SignDock/zh-Hans.lproj/Localizable.strings']),('Library.strings',['SignDock/Library/zh-Hans.lproj/Library.strings'])]:
    children=[]
    for path in translations:
        ref=file(path,'text.plist.strings')
        objects[ref]['name']='zh-Hans'
        children.append(ref)
    group=obj('localization:'+table,isa='PBXVariantGroup',children=children,name=table,sourceTree='<group>')
    app_resources.append(obj('build:localization:'+table,isa='PBXBuildFile',fileRef=group))

app_product=obj('file:app.product',isa='PBXFileReference',explicitFileType='wrapper.application',includeInIndex='0',path='SignDock.app',sourceTree='BUILT_PRODUCTS_DIR')
widget_product=obj('file:widget.product',isa='PBXFileReference',explicitFileType='wrapper.app-extension',includeInIndex='0',path='SignDockWidgets.appex',sourceTree='BUILT_PRODUCTS_DIR')
test_product=obj('file:tests.product',isa='PBXFileReference',explicitFileType='wrapper.cfbundle',includeInIndex='0',path='SignDockTests.xctest',sourceTree='BUILT_PRODUCTS_DIR')
uitest_product=obj('file:uitests.product',isa='PBXFileReference',explicitFileType='wrapper.cfbundle',includeInIndex='0',path='SignDockUITests.xctest',sourceTree='BUILT_PRODUCTS_DIR')
embed=obj('build:embed.widget',isa='PBXBuildFile',fileRef=widget_product,settings={'ATTRIBUTES':['RemoveHeadersOnCopy']})
embed_phase=phase('app.embed','PBXCopyFilesBuildPhase',[embed],dstPath='',dstSubfolderSpec='13',name='Embed App Extensions')
common={'CODE_SIGN_STYLE':'Automatic','CURRENT_PROJECT_VERSION':'10','MARKETING_VERSION':'0.0.1','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'5.0','TARGETED_DEVICE_FAMILY':'1,2','PRODUCT_NAME':'$(TARGET_NAME)','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SWIFT_EMIT_LOC_STRINGS':'YES'}
app_settings=dict(common,PRODUCT_BUNDLE_IDENTIFIER='com.hamizdev.signdock',GENERATE_INFOPLIST_FILE='YES',INFOPLIST_FILE='SignDock/Info.plist',ASSETCATALOG_COMPILER_APPICON_NAME='AppIcon',LD_RUNPATH_SEARCH_PATHS=['$(inherited)','@executable_path/Frameworks'])
app_settings['ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES'] = ['DockIconTeal', 'DockIconAmber', 'DockIconRose']
app_debug={'CODE_SIGNING_ALLOWED[sdk=iphonesimulator*]':'YES','CODE_SIGN_STYLE[sdk=iphonesimulator*]':'Manual','CODE_SIGN_IDENTITY[sdk=iphonesimulator*]':'-','CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]':'scripts/Simulator.entitlements'}
file('scripts/Simulator.entitlements','text.plist.entitlements')
widget_settings=dict(common,PRODUCT_BUNDLE_IDENTIFIER='com.hamizdev.signdock.progress',GENERATE_INFOPLIST_FILE='YES',INFOPLIST_FILE='SignDockWidgets/Info.plist',APPLICATION_EXTENSION_API_ONLY='YES',SKIP_INSTALL='YES',LD_RUNPATH_SEARCH_PATHS=['$(inherited)','@executable_path/Frameworks','@executable_path/../../Frameworks'])
test_settings=dict(common,PRODUCT_BUNDLE_IDENTIFIER='com.hamizdev.signdock.tests',GENERATE_INFOPLIST_FILE='YES',BUNDLE_LOADER='$(TEST_HOST)',TEST_HOST='$(BUILT_PRODUCTS_DIR)/SignDock.app/SignDock',TEST_TARGET_NAME='SignDock',LD_RUNPATH_SEARCH_PATHS=['$(inherited)','@executable_path/Frameworks','@loader_path/Frameworks'])
uitest_settings=dict(common,PRODUCT_BUNDLE_IDENTIFIER='com.hamizdev.signdock.uitests',GENERATE_INFOPLIST_FILE='YES',TEST_TARGET_NAME='SignDock',LD_RUNPATH_SEARCH_PATHS=['$(inherited)','@executable_path/Frameworks','@loader_path/Frameworks'])
obj('target.app',isa='PBXNativeTarget',buildConfigurationList=configurations('app',app_settings,app_debug),buildPhases=[app_sources,phase('app.frameworks','PBXFrameworksBuildPhase',[framework('zip',zip_product,'app'),framework('zstd',zstd_product,'app'),framework('rork',rork_product,'app')]),phase('app.resources','PBXResourcesBuildPhase',app_resources),embed_phase],buildRules=[],dependencies=[dependency('SignDockWidgets',widget_id)],name='SignDock',productName='SignDock',productReference=app_product,productType='com.apple.product-type.application',packageProductDependencies=[zip_product,zstd_product,rork_product])
obj('target.widget',isa='PBXNativeTarget',buildConfigurationList=configurations('widget',widget_settings),buildPhases=[widget_sources,phase('widget.frameworks','PBXFrameworksBuildPhase',[]),phase('widget.resources','PBXResourcesBuildPhase',[])],buildRules=[],dependencies=[],name='SignDockWidgets',productName='SignDockWidgets',productReference=widget_product,productType='com.apple.product-type.app-extension')
obj('target.tests',isa='PBXNativeTarget',buildConfigurationList=configurations('tests',test_settings),buildPhases=[test_sources,phase('tests.frameworks','PBXFrameworksBuildPhase',[framework('zip',zip_product,'tests')]),phase('tests.resources','PBXResourcesBuildPhase',[])],buildRules=[],dependencies=[dependency('SignDock',app_id)],name='SignDockTests',productName='SignDockTests',productReference=test_product,productType='com.apple.product-type.bundle.unit-test',packageProductDependencies=[zip_product])
obj('target.uitests',isa='PBXNativeTarget',buildConfigurationList=configurations('uitests',uitest_settings),buildPhases=[uitest_sources,phase('uitests.frameworks','PBXFrameworksBuildPhase',[]),phase('uitests.resources','PBXResourcesBuildPhase',[])],buildRules=[],dependencies=[dependency('SignDock',app_id)],name='SignDockUITests',productName='SignDockUITests',productReference=uitest_product,productType='com.apple.product-type.bundle.ui-testing')

project_configs=configurations('project',{'CLANG_ENABLE_MODULES':'YES','CLANG_ENABLE_OBJC_ARC':'YES','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SDKROOT':'iphoneos','SWIFT_VERSION':'5.0','DEBUG_INFORMATION_FORMAT':'dwarf-with-dsym','SWIFT_OPTIMIZATION_LEVEL':'-O','SWIFT_COMPILATION_MODE':'wholemodule'},{'DEBUG_INFORMATION_FORMAT':'dwarf','SWIFT_OPTIMIZATION_LEVEL':'-Onone','SWIFT_COMPILATION_MODE':'singlefile','ENABLE_TESTABILITY':'YES','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG','ONLY_ACTIVE_ARCH':'YES'})
product_group=obj('group:products',isa='PBXGroup',children=[app_product,widget_product,test_product,uitest_product],name='Products',sourceTree='<group>')
localized_children={child for value in objects.values() if value.get('isa')=='PBXVariantGroup' for child in value['children']}
references=[ref for ref in allrefs.values() if ref not in localized_children]+[identifier('localization:Localizable.strings'),identifier('localization:Library.strings')]
main_group=obj('group:main',isa='PBXGroup',children=references+[product_group],sourceTree='<group>')
obj('project',isa='PBXProject',attributes={'BuildIndependentTargetsInParallel':'1','LastSwiftUpdateCheck':'2720','LastUpgradeCheck':'2720','TargetAttributes':{app_id:{'CreatedOnToolsVersion':'16.4'},widget_id:{'CreatedOnToolsVersion':'16.4'},tests_id:{'CreatedOnToolsVersion':'16.4','TestTargetID':app_id},uitests_id:{'CreatedOnToolsVersion':'27.2','TestTargetID':app_id}}},buildConfigurationList=project_configs,compatibilityVersion='Xcode 14.0',developmentRegion='en',hasScannedForEncodings='0',knownRegions=['en','Base','zh-Hans'],mainGroup=main_group,productRefGroup=product_group,projectDirPath='',projectRoot='',targets=[app_id,widget_id,tests_id,uitests_id],packageReferences=[zip_package,zstd_package,rork_package])
project={'archiveVersion':'1','classes':{},'objectVersion':'56','objects':objects,'rootObject':main_id}
(ROOT/'SignDock.xcodeproj/project.pbxproj').write_text('// !$*UTF8*$!\n'+serialize(project)+'\n')

scheme=ET.Element('Scheme',LastUpgradeVersion='2720',version='1.3')
build=ET.SubElement(scheme,'BuildAction',parallelizeBuildables='YES',buildImplicitDependencies='YES')
entries=ET.SubElement(build,'BuildActionEntries')
def reference(parent, ref, name, product):
    ET.SubElement(parent,'BuildableReference',BuildableIdentifier='primary',BlueprintIdentifier=ref,BuildableName=product,BlueprintName=name,ReferencedContainer='container:SignDock.xcodeproj')
entry=ET.SubElement(entries,'BuildActionEntry',buildForTesting='YES',buildForRunning='YES',buildForProfiling='YES',buildForArchiving='YES',buildForAnalyzing='YES')
reference(entry,app_id,'SignDock','SignDock.app')
test=ET.SubElement(scheme,'TestAction',buildConfiguration='Debug',selectedDebuggerIdentifier='Xcode.DebuggerFoundation.Debugger.LLDB',selectedLauncherIdentifier='Xcode.IDEFoundation.Launcher.LLDB',shouldUseLaunchSchemeArgsEnv='YES')
testables=ET.SubElement(test,'Testables')
testable=ET.SubElement(testables,'TestableReference',skipped='NO')
reference(testable,tests_id,'SignDockTests','SignDockTests.xctest')
reference(ET.SubElement(testables,'TestableReference',skipped='NO'),uitests_id,'SignDockUITests','SignDockUITests.xctest')
launch=ET.SubElement(scheme,'LaunchAction',buildConfiguration='Debug',selectedDebuggerIdentifier='Xcode.DebuggerFoundation.Debugger.LLDB',selectedLauncherIdentifier='Xcode.IDEFoundation.Launcher.LLDB',launchStyle='0',useCustomWorkingDirectory='NO',ignoresPersistentStateOnLaunch='NO',debugDocumentVersioning='YES',debugServiceExtension='internal',allowLocationSimulation='YES')
reference(ET.SubElement(launch,'BuildableProductRunnable',runnableDebuggingMode='0'),app_id,'SignDock','SignDock.app')
profile=ET.SubElement(scheme,'ProfileAction',buildConfiguration='Release',shouldUseLaunchSchemeArgsEnv='YES',savedToolIdentifier='',useCustomWorkingDirectory='NO',debugDocumentVersioning='YES')
reference(ET.SubElement(profile,'BuildableProductRunnable',runnableDebuggingMode='0'),app_id,'SignDock','SignDock.app')
ET.SubElement(scheme,'AnalyzeAction',buildConfiguration='Debug')
ET.SubElement(scheme,'ArchiveAction',buildConfiguration='Release',revealArchiveInOrganizer='YES')
ET.indent(scheme)
(ROOT/'SignDock.xcodeproj/xcshareddata/xcschemes/SignDock.xcscheme').write_bytes(ET.tostring(scheme,encoding='UTF-8',xml_declaration=True))
print(f'Generated project: {len(app_files)} app sources, {len(widget_files)} widget sources, {len(test_files)} unit test sources, {len(uitest_files)} UI test sources')
