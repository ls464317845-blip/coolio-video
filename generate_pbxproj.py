#!/usr/bin/env python3
"""Generate a minimal, valid Xcode project.pbxproj for the VideoVault app."""
import hashlib
import os

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "VideoVault")

SWIFT_FILES = [
    "App/VideoVaultApp.swift",
    "App/ThemeManager.swift",
    "App/AppSettings.swift",
    "Models/Enums.swift",
    "Models/VideoItem.swift",
    "Models/PlaybackProgressStore.swift",
    "Models/VideoLibrary.swift",
    "Crypto/CryptoManager.swift",
    "Crypto/KeychainManager.swift",
    "Crypto/BiometricAuth.swift",
    "Player/SystemVolume.swift",
    "Player/PlayerViewModel.swift",
    "Player/PlayerView.swift",
    "Player/SubtitleManager.swift",
    "Player/PictureInPictureController.swift",
    "Player/PiPManager.swift",
    "Player/PlayerTransform.swift",
    "Player/FolderPicker.swift",
    "Views/EpisodeSheet.swift",
    "Views/ContentView.swift",
    "Views/VideosView.swift",
    "Views/VaultView.swift",
    "Views/SettingsView.swift",
    "Views/PlayerScreen.swift",
    "Views/DesignSystem.swift",
]


def oid(key):
    """Deterministic 24-hex object id."""
    return hashlib.sha1(key.encode("utf-8")).hexdigest()[:24].upper()


PROJ = oid("PROJECT")
MAIN_GROUP = oid("MAIN_GROUP")
PRODUCTS_GROUP = oid("PRODUCTS_GROUP")
APP_TARGET = oid("APP_TARGET")
PRODUCT_REF = oid("PRODUCT_REF")
SOURCES_PHASE = oid("SOURCES_PHASE")
FRAMEWORKS_PHASE = oid("FRAMEWORKS_PHASE")
RESOURCES_PHASE = oid("RESOURCES_PHASE")
INFO_PLIST_REF = oid("INFO_PLIST")
ASSETS_REF = oid("ASSETS")
PROJECT_CONFIG_LIST = oid("PROJECT_CONFIG_LIST")
TARGET_CONFIG_LIST = oid("TARGET_CONFIG_LIST")
PROJ_DEBUG = oid("PROJ_DEBUG")
PROJ_RELEASE = oid("PROJ_RELEASE")
TGT_DEBUG = oid("TGT_DEBUG")
TGT_RELEASE = oid("TGT_RELEASE")

file_refs = {}
build_files = {}
for rel in SWIFT_FILES:
    file_refs[rel] = oid("FILE_REF::" + rel)
    build_files[rel] = oid("BUILD_FILE::" + rel)

# Group hierarchy by folder
FOLDER_ORDER = ["App", "Models", "Crypto", "Player", "Views"]
folder_group_ids = {f: oid("GROUP::" + f) for f in FOLDER_ORDER}


def quote(s):
    return s if (s.startswith('"') and s.endswith('"')) else '"%s"' % s


lines = []
add = lines.append

add("// !$*UTF8*$!")
add("{")
add("\tarchiveVersion = 1;")
add("\tclasses = {")
add("\t};")
add("\tobjectVersion = 56;")
add("\tobjects = {")

# PBXBuildFile
add("\n/* Begin PBXBuildFile section */")
for rel in SWIFT_FILES:
    add("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };" % (
        build_files[rel], os.path.basename(rel), file_refs[rel], os.path.basename(rel)))
add("\t\t%s /* Assets.xcassets in Resources */ = {isa = PBXBuildFile; fileRef = %s /* Assets.xcassets */; };" % (
    oid("BF_ASSETS"), ASSETS_REF))
add("/* End PBXBuildFile section */")

# PBXFileReference
add("\n/* Begin PBXFileReference section */")
for rel in SWIFT_FILES:
    add("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = \"<group>\"; };" % (
        file_refs[rel], os.path.basename(rel), quote(os.path.basename(rel))))
add("\t\t%s /* VideoVault.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = VideoVault.app; sourceTree = BUILT_PRODUCTS_DIR; };" % PRODUCT_REF)
add("\t\t%s /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = %s; sourceTree = \"<group>\"; };" % (INFO_PLIST_REF, quote("VideoVault/Info.plist")))
add("\t\t%s /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = %s; sourceTree = \"<group>\"; };" % (ASSETS_REF, quote("VideoVault/Resources/Assets.xcassets")))
add("/* End PBXFileReference section */")

# PBXFrameworksBuildPhase
add("\n/* Begin PBXFrameworksBuildPhase section */")
add("\t\t%s /* Frameworks */ = {" % FRAMEWORKS_PHASE)
add("\t\t\tisa = PBXFrameworksBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXFrameworksBuildPhase section */")

# PBXGroup
add("\n/* Begin PBXGroup section */")
add("\t\t%s = {" % MAIN_GROUP)
add("\t\t\tisa = PBXGroup;")
add("\t\t\tchildren = (")
for f in FOLDER_ORDER:
    add("\t\t\t\t%s /* %s */," % (folder_group_ids[f], f))
add("\t\t\t\t%s /* Info.plist */," % INFO_PLIST_REF)
add("\t\t\t\t%s /* Assets.xcassets */," % ASSETS_REF)
add("\t\t\t\t%s /* Products */," % PRODUCTS_GROUP)
add("\t\t\t);")
add("\t\t\tsourceTree = \"<group>\";")
add("\t\t};")
for f in FOLDER_ORDER:
    add("\t\t%s /* %s */ = {" % (folder_group_ids[f], f))
    add("\t\t\tisa = PBXGroup;")
    add("\t\t\tchildren = (")
    for rel in SWIFT_FILES:
        if rel.startswith(f + "/"):
            add("\t\t\t\t%s /* %s */," % (file_refs[rel], os.path.basename(rel)))
    add("\t\t\t);")
    add("\t\t\tpath = %s;" % quote("VideoVault/" + f))
    add("\t\t\tsourceTree = \"<group>\";")
    add("\t\t};")
add("\t\t%s /* Products */ = {" % PRODUCTS_GROUP)
add("\t\t\tisa = PBXGroup;")
add("\t\t\tchildren = (")
add("\t\t\t\t%s /* VideoVault.app */," % PRODUCT_REF)
add("\t\t\t);")
add("\t\t\tname = Products;")
add("\t\t\tsourceTree = \"<group>\";")
add("\t\t};")
add("/* End PBXGroup section */")

# PBXNativeTarget
add("\n/* Begin PBXNativeTarget section */")
add("\t\t%s /* VideoVault */ = {" % APP_TARGET)
add("\t\t\tisa = PBXNativeTarget;")
add("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXNativeTarget \"VideoVault\" */;" % TARGET_CONFIG_LIST)
add("\t\t\tbuildPhases = (")
add("\t\t\t\t%s /* Sources */," % SOURCES_PHASE)
add("\t\t\t\t%s /* Frameworks */," % FRAMEWORKS_PHASE)
add("\t\t\t\t%s /* Resources */," % RESOURCES_PHASE)
add("\t\t\t);")
add("\t\t\tbuildRules = (")
add("\t\t\t);")
add("\t\t\tdependencies = (")
add("\t\t\t);")
add("\t\t\tname = VideoVault;")
add("\t\t\tproductName = VideoVault;")
add("\t\t\tproductReference = %s /* VideoVault.app */;" % PRODUCT_REF)
add("\t\t\tproductType = \"com.apple.product-type.application\";")
add("\t\t};")
add("/* End PBXNativeTarget section */")

# PBXProject
add("\n/* Begin PBXProject section */")
add("\t\t%s /* Project object */ = {" % PROJ)
add("\t\t\tisa = PBXProject;")
add("\t\t\tattributes = {")
add("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
add("\t\t\t\tLastSwiftUpdateCheck = 1600;")
add("\t\t\t\tLastUpgradeCheck = 1600;")
add("\t\t\t};")
add("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXProject \"VideoVault\" */;" % PROJECT_CONFIG_LIST)
add("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
add("\t\t\tdevelopmentRegion = en;")
add("\t\t\thasScannedForEncodings = 0;")
add("\t\t\tknownRegions = (")
add("\t\t\t\ten,")
add("\t\t\t\tBase,")
add("\t\t\t);")
add("\t\t\tmainGroup = %s;" % MAIN_GROUP)
add("\t\t\tproductRefGroup = %s /* Products */;" % PRODUCTS_GROUP)
add("\t\t\tprojectDirPath = \"\";")
add("\t\t\tprojectRoot = \"\";")
add("\t\t\ttargets = (")
add("\t\t\t\t%s /* VideoVault */," % APP_TARGET)
add("\t\t\t);")
add("\t\t};")
add("/* End PBXProject section */")

# PBXResourcesBuildPhase
add("\n/* Begin PBXResourcesBuildPhase section */")
add("\t\t%s /* Resources */ = {" % RESOURCES_PHASE)
add("\t\t\tisa = PBXResourcesBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
add("\t\t\t\t%s /* Assets.xcassets in Resources */," % oid("BF_ASSETS"))
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXResourcesBuildPhase section */")

# PBXSourcesBuildPhase
add("\n/* Begin PBXSourcesBuildPhase section */")
add("\t\t%s /* Sources */ = {" % SOURCES_PHASE)
add("\t\t\tisa = PBXSourcesBuildPhase;")
add("\t\t\tbuildActionMask = 2147483647;")
add("\t\t\tfiles = (")
for rel in SWIFT_FILES:
    add("\t\t\t\t%s /* %s in Sources */," % (build_files[rel], os.path.basename(rel)))
add("\t\t\t);")
add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
add("\t\t};")
add("/* End PBXSourcesBuildPhase section */")

# XCBuildConfiguration
add("\n/* Begin XCBuildConfiguration section */")
proj_common = [
    ("ALWAYS_SEARCH_USER_PATHS", "NO"),
    ("CLANG_ENABLE_OBJC_ARC", "YES"),
    ("COPY_PHASE_STRIP", "NO"),
    ("ENABLE_STRICT_OBJC_MSGSEND", "YES"),
    ("GCC_C_LANGUAGE_STANDARD", "gnu17"),
    ("IPHONEOS_DEPLOYMENT_TARGET", "17.0"),
    ("SDKROOT", "iphoneos"),
    ("SWIFT_VERSION", "5.0"),
    ("TARGETED_DEVICE_FAMILY", "1,2"),
]
for cfg_id, cfg_name, is_debug in [(PROJ_DEBUG, "Debug", True), (PROJ_RELEASE, "Release", False)]:
    add("\t\t%s /* %s */ = {" % (cfg_id, cfg_name))
    add("\t\t\tisa = XCBuildConfiguration;")
    add("\t\t\tbuildSettings = {")
    for k, v in proj_common:
        add("\t\t\t\t%s = %s;" % (k, quote(v)))
    if is_debug:
        add("\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;")
        add("\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = \"-Onone\";")
        add("\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;")
        add("\t\t\t\tENABLE_TESTABILITY = YES;")
    else:
        add("\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = \"-O\";")
        add("\t\t\t\tDEBUG_INFORMATION_FORMAT = \"dwarf-with-dsym\";")
        add("\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;")
    add("\t\t\t};")
    add("\t\t\tname = %s;" % cfg_name)
    add("\t\t};")

tgt_common = [
    ("ASSETCATALOG_COMPILER_APPICON_NAME", "AppIcon"),
    ("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME", "AccentColor"),
    ("CODE_SIGN_STYLE", "Automatic"),
    ("CURRENT_PROJECT_VERSION", "1"),
    ("DEVELOPMENT_LANGUAGE", "zh_CN"),
    ("GENERATE_INFOPLIST_FILE", "YES"),
    ("INFOPLIST_FILE", "VideoVault/Info.plist"),
    ("MARKETING_VERSION", "1.5"),
    ("PRODUCT_BUNDLE_IDENTIFIER", "com.coolio.xsplayer"),
    ("PRODUCT_NAME", "$(TARGET_NAME)"),
    ("SWIFT_EMIT_LOC_STRINGS", "YES"),
    ("SWIFT_VERSION", "5.0"),
    ("TARGETED_DEVICE_FAMILY", "1,2"),
    ("SUPPORTED_PLATFORMS", "iphoneos iphonesimulator"),
]
for cfg_id, cfg_name, is_debug in [(TGT_DEBUG, "Debug", True), (TGT_RELEASE, "Release", False)]:
    add("\t\t%s /* %s */ = {" % (cfg_id, cfg_name))
    add("\t\t\tisa = XCBuildConfiguration;")
    add("\t\t\tbuildSettings = {")
    for k, v in tgt_common:
        add("\t\t\t\t%s = %s;" % (k, quote(v)))
    if is_debug:
        add("\t\t\t\tCODE_SIGN_IDENTITY = \"iPhone Developer\";")
    else:
        add("\t\t\t\tCODE_SIGN_IDENTITY = \"iPhone Distribution\";")
    add("\t\t\t};")
    add("\t\t\tname = %s;" % cfg_name)
    add("\t\t};")
add("/* End XCBuildConfiguration section */")

# XCConfigurationList
add("\n/* Begin XCConfigurationList section */")
add("\t\t%s /* Build configuration list for PBXProject \"VideoVault\" */ = {" % PROJECT_CONFIG_LIST)
add("\t\t\tisa = XCConfigurationList;")
add("\t\t\tbuildConfigurations = (")
add("\t\t\t\t%s /* Debug */," % PROJ_DEBUG)
add("\t\t\t\t%s /* Release */," % PROJ_RELEASE)
add("\t\t\t);")
add("\t\t\tdefaultConfigurationIsVisible = 0;")
add("\t\t\tdefaultConfigurationName = Release;")
add("\t\t};")
add("\t\t%s /* Build configuration list for PBXNativeTarget \"VideoVault\" */ = {" % TARGET_CONFIG_LIST)
add("\t\t\tisa = XCConfigurationList;")
add("\t\t\tbuildConfigurations = (")
add("\t\t\t\t%s /* Debug */," % TGT_DEBUG)
add("\t\t\t\t%s /* Release */," % TGT_RELEASE)
add("\t\t\t);")
add("\t\t\tdefaultConfigurationIsVisible = 0;")
add("\t\t\tdefaultConfigurationName = Release;")
add("\t\t};")
add("/* End XCConfigurationList section */")

add("\t};")
add("\trootObject = %s /* Project object */;" % PROJ)
add("}")

out = os.path.join(ROOT, "VideoVault.xcodeproj", "project.pbxproj")
with open(out, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print("Wrote", out)
print("Swift files:", len(SWIFT_FILES))
