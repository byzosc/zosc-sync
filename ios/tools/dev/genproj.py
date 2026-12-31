"""Writes ios/OscSync.xcodeproj. Run once by hand when targets change; Xcode can edit the result as usual."""
import os, sys
root = sys.argv[1]
def I(kind, n): return f'{kind}{n:022X}'
# ids: A0 project things, B0 groups, C0 targets, D0 products, E0 phases, F0 configurations
P, MAIN, PRODUCTS = I('A0', 1), I('A0', 2), I('A0', 3)
folders = ['OscSync', 'Shared', 'Intents', 'Broadcast', 'Widgets', 'Tests', 'UITests', 'TestSupport']
G = {f: I('B0', i + 1) for i, f in enumerate(folders)}; G['apple'] = I('B0', 100); G['gen'] = I('B0', 101); G['kit'] = I('B0', 102)
OUTSIDE = {'apple': '../apple', 'gen': '../design/gen/apple', 'kit': '../design/kit/apple'}
targets = [
    # name, type, product file, file type, folders, bundle id suffix, extra settings
    ('OscSync', 'application', 'OscSync.app', 'wrapper.application', ['OscSync', 'Shared', 'Intents', 'apple', 'gen', 'kit'], '', {
        'ASSETCATALOG_COMPILER_APPICON_NAME': 'AppIcon', 'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME': 'AccentColor', 'INFOPLIST_FILE': 'Config/App-Info.plist', 'CODE_SIGN_ENTITLEMENTS': 'Config/Shared.entitlements', 'TARGETED_DEVICE_FAMILY': '"1,2"',
        'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone': '"UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"',
        'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad': '"UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"',
        'INFOPLIST_KEY_LSApplicationCategoryType': '"public.app-category.music"', 'INFOPLIST_KEY_UIApplicationSceneManifest_Generation': 'YES', 'LD_RUNPATH_SEARCH_PATHS': '"$(inherited) @executable_path/Frameworks"'}),
    ('OscSyncBroadcast', 'app-extension', 'OscSyncBroadcast.appex', '"wrapper.app-extension"', ['Broadcast', 'Shared', 'apple'], '.broadcast', {'INFOPLIST_FILE': '"Config/Broadcast-Info.plist"', 'CODE_SIGN_ENTITLEMENTS': 'Config/Shared.entitlements'}),
    ('OscSyncWidgets', 'app-extension', 'OscSyncWidgets.appex', '"wrapper.app-extension"', ['Widgets', 'Shared', 'Intents', 'apple', 'gen', 'kit'], '.widgets', {'INFOPLIST_FILE': '"Config/Widgets-Info.plist"', 'CODE_SIGN_ENTITLEMENTS': 'Config/Shared.entitlements', 'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME': 'AccentColor'}),
    ('OscSyncTests', 'bundle.unit-test', 'OscSyncTests.xctest', 'wrapper.cfbundle', ['Tests', 'TestSupport'], '.tests', {'TEST_HOST': '"$(BUILT_PRODUCTS_DIR)/OscSync.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/OscSync"', 'BUNDLE_LOADER': '"$(TEST_HOST)"'}),
    ('OscSyncUITests', 'bundle.ui-testing', 'OscSyncUITests.xctest', 'wrapper.cfbundle', ['UITests', 'TestSupport'], '.uitests', {'TEST_TARGET_NAME': 'OscSync'}),
]
have = {f for f in folders if os.path.isdir(os.path.join(root, f)) and any(not n.startswith('.') for n in os.listdir(os.path.join(root, f)))}
targets = [t for t in targets if t[4][0] in have]
T = {t[0]: I('C0', i + 1) for i, t in enumerate(targets)}; R = {t[0]: I('D0', i + 1) for i, t in enumerate(targets)}
o = []; w = o.append
def plist(d): return '{' + ' '.join(f'{k} = {v};' for k, v in d.items()) + '}'
def arr(xs): return '(' + ', '.join(xs) + ')'
w('// !$*UTF8*$!\n{\n\tarchiveVersion = 1; classes = {}; objectVersion = 77;\n\tobjects = {')
L = lambda s: w('\t\t' + s)
L(f'{P} = {{isa = PBXProject; attributes = {{BuildIndependentTargetsInParallel = 1; LastUpgradeCheck = 2710;}}; buildConfigurationList = {I("F0", 1)}; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base, "zh-Hans", ja, es, fr); mainGroup = {MAIN}; productRefGroup = {PRODUCTS}; projectDirPath = ""; projectRoot = ""; targets = {arr(T.values())};}};')
used = [f for f in folders if any(f in t[4] for t in targets)]
L(f'{MAIN} = {{isa = PBXGroup; children = {arr([G[f] for f in used] + [G[f] for f in OUTSIDE] + [PRODUCTS])}; sourceTree = "<group>";}};')
L(f'{PRODUCTS} = {{isa = PBXGroup; children = {arr(R.values())}; name = Products; sourceTree = "<group>";}};')
for f in used: L(f'{G[f]} = {{isa = PBXFileSystemSynchronizedRootGroup; path = {f}; sourceTree = "<group>";}};')
# The app icon and the Mac's files lie in the same folder, but don't belong into the bundles
SKIP = {'gen': [os.path.relpath(os.path.join(d, n), os.path.join(root, OUTSIDE['gen'])) for top in ('AppIcon.appiconset', 'mac') for d, _, ns in os.walk(os.path.join(root, OUTSIDE['gen'], top)) for n in sorted(ns)]}
for k, (f, at) in enumerate(OUTSIDE.items()):
    ex = []
    if SKIP.get(f):
        for m, t in enumerate(targets):
            if f in t[4]: x = I('E5', k * 16 + m + 1); ex.append(x); L(f'{x} = {{isa = PBXFileSystemSynchronizedBuildFileExceptionSet; membershipExceptions = {arr(chr(34) + p + chr(34) for p in SKIP[f])}; target = {T[t[0]]};}};')
    name = f if f == 'apple' else chr(34) + 'design ' + f + chr(34)
    L(f'{G[f]} = {{isa = PBXFileSystemSynchronizedRootGroup; {"exceptions = " + arr(ex) + "; " if ex else ""}name = {name}; path = {at}; sourceTree = "<group>";}};')
exts = [t for t in targets if 'extension' in t[1]]
for i, (n, ty, prod, ft, fs, suf, extra) in enumerate(targets):
    L(f'{R[n]} = {{isa = PBXFileReference; explicitFileType = {ft}; includeInIndex = 0; path = {prod}; sourceTree = BUILT_PRODUCTS_DIR;}};')
    ph = [I('E0', i * 16 + k) for k in (1, 2, 3)]; deps = []
    for k, p in zip(('Sources', 'Frameworks', 'Resources'), ph): L(f'{p} = {{isa = PBX{k}BuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;}};')
    def depend(on, k):
        a, b = I('E1', i * 16 + k), I('E2', i * 16 + k)
        L(f'{b} = {{isa = PBXContainerItemProxy; containerPortal = {P}; proxyType = 1; remoteGlobalIDString = {T[on]}; remoteInfo = {on};}};'); L(f'{a} = {{isa = PBXTargetDependency; target = {T[on]}; targetProxy = {b};}};'); deps.append(a)
    if n == 'OscSync':
        files = []
        for k, e in enumerate(exts): b = I('E3', k + 1); files.append(b); L(f'{b} = {{isa = PBXBuildFile; fileRef = {R[e[0]]}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy);}};}};'); depend(e[0], k + 1)
        c = I('E4', 13); ph.append(c); L(f'{c} = {{isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = {arr(files)}; name = "Embed Foundation Extensions"; runOnlyForDeploymentPostprocessing = 0;}};')
    if 'bundle.' in ty: depend('OscSync', 1)
    L(f'{T[n]} = {{isa = PBXNativeTarget; buildConfigurationList = {I("F1", i + 1)}; buildPhases = {arr(ph)}; buildRules = (); dependencies = {arr(deps)}; fileSystemSynchronizedGroups = {arr([G[f] for f in fs if f in used or f in OUTSIDE])}; name = {n}; productName = {n}; productReference = {R[n]}; productType = "com.apple.product-type.{ty}";}};')
    s = {'PRODUCT_BUNDLE_IDENTIFIER': f'com.zosc.oscsync{suf}', 'PRODUCT_NAME': '"$(TARGET_NAME)"', 'GENERATE_INFOPLIST_FILE': 'YES', **extra}
    if 'extension' in ty: s.update({'APPLICATION_EXTENSION_API_ONLY': 'YES', 'SKIP_INSTALL': 'YES', 'LD_RUNPATH_SEARCH_PATHS': '"$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"', 'TARGETED_DEVICE_FAMILY': '"1,2"'})
    if 'bundle.' in ty: s['TARGETED_DEVICE_FAMILY'] = '"1,2"'
    for k, c in enumerate(('Debug', 'Release')): L(f'{I("F2", i * 16 + k + 1)} = {{isa = XCBuildConfiguration; buildSettings = {plist(s)}; name = {c};}};')
    L(f'{I("F1", i + 1)} = {{isa = XCConfigurationList; buildConfigurations = ({I("F2", i * 16 + 1)}, {I("F2", i * 16 + 2)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};')
base = {'SDKROOT': 'iphoneos', 'IPHONEOS_DEPLOYMENT_TARGET': '17.0', 'SWIFT_VERSION': '5.0', 'MARKETING_VERSION': '1.0', 'CURRENT_PROJECT_VERSION': '1', 'CODE_SIGN_STYLE': 'Automatic', 'LOCALIZATION_PREFERS_STRING_CATALOGS': 'YES', 'SWIFT_EMIT_LOC_STRINGS': 'YES', 'ENABLE_USER_SCRIPT_SANDBOXING': 'YES', 'CLANG_ENABLE_MODULES': 'YES'}
deb = {**base, 'ONLY_ACTIVE_ARCH': 'YES', 'DEBUG_INFORMATION_FORMAT': 'dwarf', 'SWIFT_OPTIMIZATION_LEVEL': '"-Onone"', 'SWIFT_ACTIVE_COMPILATION_CONDITIONS': 'DEBUG', 'ENABLE_TESTABILITY': 'YES'}
rel = {**base, 'SWIFT_COMPILATION_MODE': 'wholemodule', 'DEBUG_INFORMATION_FORMAT': '"dwarf-with-dsym"', 'VALIDATE_PRODUCT': 'YES'}
L(f'{I("F0", 2)} = {{isa = XCBuildConfiguration; buildSettings = {plist(deb)}; name = Debug;}};'); L(f'{I("F0", 3)} = {{isa = XCBuildConfiguration; buildSettings = {plist(rel)}; name = Release;}};')
L(f'{I("F0", 1)} = {{isa = XCConfigurationList; buildConfigurations = ({I("F0", 2)}, {I("F0", 3)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};')
w('\t};\n\trootObject = ' + P + ';\n}')
d = os.path.join(root, 'OscSync.xcodeproj'); os.makedirs(os.path.join(d, 'xcshareddata/xcschemes'), exist_ok=True)
open(os.path.join(d, 'project.pbxproj'), 'w').write('\n'.join(o) + '\n')
ref = lambda n: f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{T[n]}" BuildableName="{[t[2] for t in targets if t[0] == n][0]}" BlueprintName="{n}" ReferencedContainer="container:OscSync.xcodeproj"/>'
tests = ''.join(f'\n         <TestableReference skipped="NO" parallelizable="NO">{ref(n)}</TestableReference>' for n in ('OscSyncTests', 'OscSyncUITests') if n in T)
open(os.path.join(d, 'xcshareddata/xcschemes/OscSync.xcscheme'), 'w').write(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2710" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref('OscSync')}</BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>{tests}
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">{ref('OscSync')}</BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">{ref('OscSync')}</BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
print('targets:', ', '.join(T))
