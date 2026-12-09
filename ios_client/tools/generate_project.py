"""Generate a dependency-free Xcode project (Python standard library only)."""
import hashlib
from pathlib import Path
import plistlib

ROOT = Path(__file__).resolve().parents[1]


def ident(value):
    return hashlib.sha256(value.encode()).hexdigest()[:24].upper()


def quote(value):
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


def generate():
    objects = []

    def add(name, isa, content):
        objects.append(f'\t\t{ident(name)} = {{isa = {isa}; {content}}};')
        return ident(name)

    source_refs = {}
    for group in ('WaterClient', 'WaterClientTests'):
        refs, builds = [], []
        for path in sorted((ROOT / group).glob('*')):
            if path.suffix not in ('.swift', '.json', '.plist', '.xcassets'):
                continue
            key = str(path.relative_to(ROOT)).replace('\\', '/')
            kind = {'.swift': 'sourcecode.swift', '.json': 'text.json', '.plist': 'text.plist.xml', '.xcassets': 'folder.assetcatalog'}[path.suffix]
            refs.append(add(key, 'PBXFileReference', f'lastKnownFileType = {kind}; path = {quote(path.name)}; sourceTree = "<group>"; '))
            if path.suffix in ('.swift', '.json', '.xcassets'):
                builds.append((path.suffix, add('build:' + key, 'PBXBuildFile', f'fileRef = {ident(key)}; ')))
        source_refs[group] = builds
        add('group:' + group, 'PBXGroup', f'children = ({", ".join(refs)},); path = {group}; sourceTree = "<group>"; ')

    for target, product, kind in [('WaterClient', 'WaterClient.app', 'wrapper.application'), ('WaterClientTests', 'WaterClientTests.xctest', 'wrapper.cfbundle')]:
        add('product:' + target, 'PBXFileReference', f'explicitFileType = {kind}; includeInIndex = 0; path = {product}; sourceTree = BUILT_PRODUCTS_DIR; ')
        for phase, isa, extensions in [('sources', 'PBXSourcesBuildPhase', ('.swift',)), ('resources', 'PBXResourcesBuildPhase', ('.json', '.xcassets')), ('frameworks', 'PBXFrameworksBuildPhase', ())]:
            files = [ref for ext, ref in source_refs[target] if ext in extensions]
            add(target + ':' + phase, isa, f'buildActionMask = 2147483647; files = ({", ".join(files)}{"," if files else ""}); runOnlyForDeploymentPostprocessing = 0; ')

    add('proxy', 'PBXContainerItemProxy', f'containerPortal = {ident("project")}; proxyType = 1; remoteGlobalIDString = {ident("target:WaterClient")}; remoteInfo = WaterClient; ')
    add('dependency', 'PBXTargetDependency', f'target = {ident("target:WaterClient")}; targetProxy = {ident("proxy")}; ')

    for owner in ('project', 'WaterClient', 'WaterClientTests'):
        for config in ('Debug', 'Release'):
            settings = dict(SWIFT_VERSION='5.0', IPHONEOS_DEPLOYMENT_TARGET='16.0', SWIFT_STRICT_CONCURRENCY='minimal',
                            CLANG_ENABLE_MODULES='YES', CLANG_ENABLE_OBJC_ARC='YES', SDKROOT='iphoneos',
                            CODE_SIGN_STYLE='Automatic', TARGETED_DEVICE_FAMILY='1,2')
            if config == 'Debug':
                settings.update(SWIFT_OPTIMIZATION_LEVEL='-Onone', DEBUG_INFORMATION_FORMAT='dwarf', ENABLE_TESTABILITY='YES',
                                SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG $(inherited)', ONLY_ACTIVE_ARCH='YES')
            else:
                settings.update(SWIFT_OPTIMIZATION_LEVEL='-O', DEBUG_INFORMATION_FORMAT='dwarf-with-dsym', SWIFT_COMPILATION_MODE='wholemodule')
            if owner != 'project':
                settings.update(PRODUCT_NAME='$(TARGET_NAME)', SUPPORTED_PLATFORMS='iphoneos iphonesimulator',
                                PRODUCT_BUNDLE_IDENTIFIER='xin.uyxy.MinimalWater' + ('.Tests' if owner.endswith('Tests') else ''),
                                LD_RUNPATH_SEARCH_PATHS='$(inherited) @executable_path/Frameworks @loader_path/Frameworks')
                if owner.endswith('Tests'):
                    settings.update(GENERATE_INFOPLIST_FILE='YES', TEST_HOST='$(BUILT_PRODUCTS_DIR)/WaterClient.app/WaterClient',
                                    BUNDLE_LOADER='$(TEST_HOST)')
                else:
                    settings.update(INFOPLIST_FILE='WaterClient/Info.plist', GENERATE_INFOPLIST_FILE='NO',
                                    ASSETCATALOG_COMPILER_APPICON_NAME='AppIcon',
                                    CURRENT_PROJECT_VERSION='1', MARKETING_VERSION='1.0')
            body = ' '.join(f'{key} = {quote(value)};' for key, value in settings.items())
            add(owner + ':' + config, 'XCBuildConfiguration', f'buildSettings = {{{body}}}; name = {config}; ')
        add(owner + ':configs', 'XCConfigurationList', f'buildConfigurations = ({ident(owner + ":Debug")}, {ident(owner + ":Release")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; ')

    for target in ('WaterClient', 'WaterClientTests'):
        phases = ', '.join(ident(target + ':' + phase) for phase in ('sources', 'frameworks', 'resources'))
        dependency = ident('dependency') + ',' if target.endswith('Tests') else ''
        product_type = 'com.apple.product-type.bundle.unit-test' if target.endswith('Tests') else 'com.apple.product-type.application'
        add('target:' + target, 'PBXNativeTarget', f'buildConfigurationList = {ident(target + ":configs")}; buildPhases = ({phases},); buildRules = (); dependencies = ({dependency}); name = {target}; productName = {target}; productReference = {ident("product:" + target)}; productType = {quote(product_type)}; ')

    add('products', 'PBXGroup', f'children = ({ident("product:WaterClient")}, {ident("product:WaterClientTests")},); name = Products; sourceTree = "<group>"; ')
    add('main', 'PBXGroup', f'children = ({ident("group:WaterClient")}, {ident("group:WaterClientTests")}, {ident("products")},); sourceTree = "<group>"; ')
    add('project', 'PBXProject', f'attributes = {{BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 1500; TargetAttributes = {{{ident("target:WaterClientTests")} = {{TestTargetID = {ident("target:WaterClient")}; }}; }}; }}; buildConfigurationList = {ident("project:configs")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = zh_CN; hasScannedForEncodings = 0; knownRegions = (zh_CN, en, Base,); mainGroup = {ident("main")}; productRefGroup = {ident("products")}; projectDirPath = ""; projectRoot = ""; targets = ({ident("target:WaterClient")}, {ident("target:WaterClientTests")},); ')
    project = ROOT / 'WaterClient.xcodeproj'
    project.mkdir(exist_ok=True)
    (project / 'project.pbxproj').write_text('// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 56;\n\tobjects = {\n' + '\n'.join(objects) + '\n\t};\n\trootObject = ' + ident('project') + ';\n}\n', encoding='utf-8')
    scheme = project / 'xcshareddata/xcschemes/WaterClient.xcscheme'
    scheme.parent.mkdir(parents=True, exist_ok=True)
    app = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ident("target:WaterClient")}" BuildableName="WaterClient.app" BlueprintName="WaterClient" ReferencedContainer="container:WaterClient.xcodeproj"/>'
    tests = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ident("target:WaterClientTests")}" BuildableName="WaterClientTests.xctest" BlueprintName="WaterClientTests" ReferencedContainer="container:WaterClient.xcodeproj"/>'
    scheme.write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1500" version="1.3">
 <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{app}</BuildActionEntry></BuildActionEntries></BuildAction>
 <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO" parallelizable="NO">{tests}</TestableReference></Testables></TestAction>
 <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></LaunchAction>
 <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></ProfileAction>
 <AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''', encoding='utf-8')
    workspace = project / 'project.xcworkspace/contents.xcworkspacedata'
    workspace.parent.mkdir(exist_ok=True)
    workspace.write_text('<?xml version="1.0" encoding="UTF-8"?><Workspace version="1.0"><FileRef location="self:"/></Workspace>\n', encoding='utf-8')
    with (ROOT / 'WaterClient/Info.plist').open('rb') as stream:
        plistlib.load(stream)
    print('Generated', project)


if __name__ == '__main__':
    generate()
