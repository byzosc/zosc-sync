"""Writes ios/OscSyncOutput.xcodeproj, the small separate app for iOS 27. usage: genoutput.py <ios folder>"""
import os, sys
root = sys.argv[1]; gen = '../design/gen/apple'
def I(kind, n): return f'{kind}{n:022X}'
P, MAIN, PRODUCTS = I('A1', 1), I('A1', 2), I('A1', 3)
FOLDERS = {'App': 'Output/App', 'Extension': 'Output/Extension', 'Driver': 'Output/Driver', 'Shared': 'Output/Shared', 'Tests': 'Output/Tests', 'TestSupport': 'TestSupport', 'apple': '../apple', 'gen': gen, 'kit': '../design/kit/apple'}
G = {f: I('B1', i + 1) for i, f in enumerate(FOLDERS)}
C = 'Output/Config/'
TARGETS = [
    ('OscSyncOutput', 'application', 'OscSyncOutput.app', 'wrapper.application', ['App', 'Shared', 'apple', 'gen', 'kit'], '', {'INFOPLIST_FILE': f'"{C}App-Info.plist"', 'CODE_SIGN_ENTITLEMENTS': f'{C}Output.entitlements', 'ASSETCATALOG_COMPILER_APPICON_NAME': 'AppIcon', 'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME': 'AccentColor', 'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone': '"UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"', 'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad': '"UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"', 'INFOPLIST_KEY_UIApplicationSceneManifest_Generation': 'YES', 'LD_RUNPATH_SEARCH_PATHS': '"$(inherited) @executable_path/Frameworks"', 'SUPPORTED_PLATFORMS': 'iphoneos'}),
    ('OscSyncOutputExtension', 'extensionkit-extension', 'OscSyncOutputExtension.appex', '"wrapper.extensionkit-extension"', ['Extension', 'Driver', 'Shared', 'apple'], '.extension', {'INFOPLIST_FILE': f'"{C}Extension-Info.plist"', 'CODE_SIGN_ENTITLEMENTS': f'{C}Output.entitlements', 'SWIFT_INCLUDE_PATHS': '"$(SRCROOT)/Output/Driver"', 'SUPPORTED_PLATFORMS': 'iphoneos', 'APPLICATION_EXTENSION_API_ONLY': 'YES', 'SKIP_INSTALL': 'YES', 'LD_RUNPATH_SEARCH_PATHS': '"$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"'}),
    ('OscSyncOutputTests', 'bundle.unit-test', 'OscSyncOutputTests.xctest', 'wrapper.cfbundle', ['Tests', 'TestSupport', 'Driver', 'Shared', 'apple'], '.tests', {'SWIFT_INCLUDE_PATHS': '"$(SRCROOT)/Output/Driver"'}),
]
T = {t[0]: I('C1', i + 1) for i, t in enumerate(TARGETS)}; R = {t[0]: I('D1', i + 1) for i, t in enumerate(TARGETS)}
arr = lambda xs: '(' + ', '.join(xs) + ')'; plist = lambda d: '{' + ' '.join(f'{k} = {v};' for k, v in d.items()) + '}'; o = []; L = lambda s: o.append('\t\t' + s)
o.append('// !$*UTF8*$!\n{\n\tarchiveVersion = 1; classes = {}; objectVersion = 77;\n\tobjects = {')
L(f'{P} = {{isa = PBXProject; attributes = {{BuildIndependentTargetsInParallel = 1; LastUpgradeCheck = 2710;}}; buildConfigurationList = {I("F3", 1)}; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base, "zh-Hans", ja, es, fr); mainGroup = {MAIN}; productRefGroup = {PRODUCTS}; projectDirPath = ""; projectRoot = ""; targets = {arr(T.values())};}};')
L(f'{MAIN} = {{isa = PBXGroup; children = {arr(list(G.values()) + [PRODUCTS])}; sourceTree = "<group>";}};'); L(f'{PRODUCTS} = {{isa = PBXGroup; children = {arr(R.values())}; name = Products; sourceTree = "<group>";}};')
skip = {'gen': [os.path.relpath(os.path.join(d, n), os.path.join(root, gen)) for top in ('AppIcon.appiconset', 'mac') for d, _, ns in os.walk(os.path.join(root, gen, top)) for n in sorted(ns)], 'Driver': ['module.modulemap']}
for k, (f, at) in enumerate(FOLDERS.items()):
    ex = []
    for m, t in enumerate(TARGETS):
        if skip.get(f) and f in t[4]: x = I('E6', k * 16 + m + 1); ex.append(x); L(f'{x} = {{isa = PBXFileSystemSynchronizedBuildFileExceptionSet; membershipExceptions = {arr(chr(34) + p + chr(34) for p in skip[f])}; target = {T[t[0]]};}};')
    L(f'{G[f]} = {{isa = PBXFileSystemSynchronizedRootGroup; {"exceptions = " + arr(ex) + "; " if ex else ""}name = "{f}"; path = {at}; sourceTree = "<group>";}};')
for i, (n, ty, prod, ft, fs, suf, extra) in enumerate(TARGETS):
    L(f'{R[n]} = {{isa = PBXFileReference; explicitFileType = {ft}; includeInIndex = 0; path = {prod}; sourceTree = BUILT_PRODUCTS_DIR;}};')
    ph = [I('E7', i * 16 + k) for k in (1, 2, 3)]; deps = []
    for k, p in zip(('Sources', 'Frameworks', 'Resources'), ph): L(f'{p} = {{isa = PBX{k}BuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;}};')
    if n == 'OscSyncOutput':
        e, b, a, c, q = 'OscSyncOutputExtension', I('E8', 1), I('E8', 2), I('E8', 3), I('E8', 4)
        L(f'{b} = {{isa = PBXBuildFile; fileRef = {R[e]}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy);}};}};'); L(f'{q} = {{isa = PBXContainerItemProxy; containerPortal = {P}; proxyType = 1; remoteGlobalIDString = {T[e]}; remoteInfo = {e};}};'); L(f'{a} = {{isa = PBXTargetDependency; target = {T[e]}; targetProxy = {q};}};')
        L(f'{c} = {{isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = "$(EXTENSIONS_FOLDER_PATH)"; dstSubfolderSpec = 16; files = ({b}); name = "Embed ExtensionKit Extensions"; runOnlyForDeploymentPostprocessing = 0;}};'); ph.append(c); deps.append(a)
    L(f'{T[n]} = {{isa = PBXNativeTarget; buildConfigurationList = {I("F4", i + 1)}; buildPhases = {arr(ph)}; buildRules = (); dependencies = {arr(deps)}; fileSystemSynchronizedGroups = {arr(G[f] for f in fs)}; name = {n}; productName = {n}; productReference = {R[n]}; productType = "com.apple.product-type.{ty}";}};')
    s = {'PRODUCT_BUNDLE_IDENTIFIER': f'com.zosc.oscsync.output{suf}', 'PRODUCT_NAME': '"$(TARGET_NAME)"', 'GENERATE_INFOPLIST_FILE': 'YES', 'TARGETED_DEVICE_FAMILY': '"1,2"', **extra}
    for k, c in enumerate(('Debug', 'Release')): L(f'{I("F5", i * 16 + k + 1)} = {{isa = XCBuildConfiguration; buildSettings = {plist(s)}; name = {c};}};')
    L(f'{I("F4", i + 1)} = {{isa = XCConfigurationList; buildConfigurations = ({I("F5", i * 16 + 1)}, {I("F5", i * 16 + 2)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};')
base = {'SDKROOT': 'iphoneos', 'IPHONEOS_DEPLOYMENT_TARGET': '27.0', 'SWIFT_VERSION': '5.0', 'MARKETING_VERSION': '1.0', 'CURRENT_PROJECT_VERSION': '1', 'CODE_SIGN_STYLE': 'Automatic', 'LOCALIZATION_PREFERS_STRING_CATALOGS': 'YES', 'CLANG_ENABLE_MODULES': 'YES'}
deb = {**base, 'ONLY_ACTIVE_ARCH': 'YES', 'DEBUG_INFORMATION_FORMAT': 'dwarf', 'SWIFT_OPTIMIZATION_LEVEL': '"-Onone"', 'SWIFT_ACTIVE_COMPILATION_CONDITIONS': 'DEBUG', 'ENABLE_TESTABILITY': 'YES'}; rel = {**base, 'SWIFT_COMPILATION_MODE': 'wholemodule', 'DEBUG_INFORMATION_FORMAT': '"dwarf-with-dsym"', 'VALIDATE_PRODUCT': 'YES'}
L(f'{I("F3", 2)} = {{isa = XCBuildConfiguration; buildSettings = {plist(deb)}; name = Debug;}};'); L(f'{I("F3", 3)} = {{isa = XCBuildConfiguration; buildSettings = {plist(rel)}; name = Release;}};')
L(f'{I("F3", 1)} = {{isa = XCConfigurationList; buildConfigurations = ({I("F3", 2)}, {I("F3", 3)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};')
o.append('\t};\n\trootObject = ' + P + ';\n}')
d = os.path.join(root, 'OscSyncOutput.xcodeproj'); os.makedirs(os.path.join(d, 'xcshareddata/xcschemes'), exist_ok=True); open(os.path.join(d, 'project.pbxproj'), 'w').write('\n'.join(o) + '\n')
ref = lambda n: f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{T[n]}" BuildableName="{[t[2] for t in TARGETS if t[0] == n][0]}" BlueprintName="{n}" ReferencedContainer="container:OscSyncOutput.xcodeproj"/>'
def scheme(name, build, test, run):
    entry = f'<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref(build)}</BuildActionEntry>'
    open(os.path.join(d, f'xcshareddata/xcschemes/{name}.xcscheme'), 'w').write(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2710" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>{entry}</BuildActionEntries></BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>{f'<TestableReference skipped="NO" parallelizable="NO">{ref(test)}</TestableReference>' if test else ''}</Testables></TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES">{f'<BuildableProductRunnable runnableDebuggingMode="0">{ref(run)}</BuildableProductRunnable>' if run else ''}</LaunchAction>
</Scheme>
''')
scheme('OscSyncOutput', 'OscSyncOutput', None, 'OscSyncOutput'); scheme('OscSyncOutputTests', 'OscSyncOutputTests', 'OscSyncOutputTests', None)
print('targets:', ', '.join(T))
