#!/usr/bin/env python3
"""Generates MiniMusic.xcodeproj project.pbxproj with deterministic 24-hex UUIDs."""
import hashlib
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
XCODEPROJ = os.path.join(ROOT, "MiniMusic.xcodeproj")

SWIFT_FILES = [
    "AppDelegate.swift",
    "SubsonicAPI.swift",
    "AudioEngine.swift",
    "ImageDownsampler.swift",
    "MainContainerController.swift",
    "iPadSidebarController.swift",
    "LibraryViewController.swift",
    "SongListViewController.swift",
    "PlayerSheetController.swift",
    "DockPlayerController.swift",
]

RESOURCE_FILES = ["Assets.xcassets", "LaunchScreen.xib"]


def uuid(key: str) -> str:
    return hashlib.sha1(("MiniMusicUUID:" + key).encode("utf-8")).hexdigest()[:24].upper()


def quote(s: str) -> str:
    if s and all(c.isalnum() or c in "._/$():" for c in s):
        return s
    return '"' + s.replace('"', '\\"') + '"'


def list_items(items, indent="\t\t\t\t"):
    return "\n".join(f"{indent}{item}," for item in items)


# Collect object definitions: (uuid, type, body_lines)
objects = {}


def add_obj(key: str, isa: str, body: str) -> str:
    u = uuid(key)
    assert u not in objects
    objects[u] = (isa, body)
    return u


# Build files & file refs
swift_file_refs = []
swift_build_files = []
for name in SWIFT_FILES:
    ref = add_obj(f"fileref:{name}", "PBXFileReference",
                  f"\t\t\tisa = PBXFileReference;\n"
                  f"\t\t\tlastKnownFileType = sourcecode.swift;\n"
                  f"\t\t\tpath = {name};\n"
                  f"\t\t\tsourceTree = \"<group>\";")
    bf = add_obj(f"buildfile:{name}", "PBXBuildFile",
                 f"\t\t\tisa = PBXBuildFile;\n"
                 f"\t\t\tfileRef = {ref} /* {name} */;")
    swift_file_refs.append(f"{ref} /* {name} */")
    swift_build_files.append(f"{bf} /* {name} in Sources */")

res_file_refs = []
res_build_files = []
for name in RESOURCE_FILES:
    ftype = "folder.assetcatalog" if name.endswith(".xcassets") else "file.xib"
    ref = add_obj(f"fileref:{name}", "PBXFileReference",
                  f"\t\t\tisa = PBXFileReference;\n"
                  f"\t\t\tlastKnownFileType = {ftype};\n"
                  f"\t\t\tpath = {name};\n"
                  f"\t\t\tsourceTree = \"<group>\";")
    bf = add_obj(f"buildfile:{name}", "PBXBuildFile",
                 f"\t\t\tisa = PBXBuildFile;\n"
                 f"\t\t\tfileRef = {ref} /* {name} */;")
    res_file_refs.append(f"{ref} /* {name} */")
    res_build_files.append(f"{bf} /* {name} in Resources */")

plist_ref = add_obj("fileref:Info.plist", "PBXFileReference",
                    "\t\t\tisa = PBXFileReference;\n"
                    "\t\t\tlastKnownFileType = text.plist.xml;\n"
                    "\t\t\tpath = Info.plist;\n"
                    "\t\t\tsourceTree = \"<group>\";")

app_product_ref = add_obj("fileref:MiniMusic.app", "PBXFileReference",
                          "\t\t\tisa = PBXFileReference;\n"
                          "\t\t\texplicitFileType = wrapper.application;\n"
                          "\t\t\tincludeInIndex = 0;\n"
                          "\t\t\tpath = MiniMusic.app;\n"
                          "\t\t\tsourceTree = BUILT_PRODUCTS_DIR;")

# Groups
src_group = add_obj("group:MiniMusic", "PBXGroup",
                    "\t\t\tisa = PBXGroup;\n"
                    "\t\t\tchildren = (\n" +
                    "\n".join(f"\t\t\t\t{x}," for x in swift_file_refs + res_file_refs + [f"{plist_ref} /* Info.plist */"]) +
                    "\n\t\t\t);\n"
                    "\t\t\tpath = MiniMusic;\n"
                    "\t\t\tsourceTree = \"<group>\";")

products_group = add_obj("group:Products", "PBXGroup",
                         "\t\t\tisa = PBXGroup;\n"
                         "\t\t\tchildren = (\n"
                         f"\t\t\t\t{app_product_ref} /* MiniMusic.app */,\n"
                         "\t\t\t);\n"
                         "\t\t\tname = Products;\n"
                         "\t\t\tsourceTree = \"<group>\";")

main_group = add_obj("group:main", "PBXGroup",
                     "\t\t\tisa = PBXGroup;\n"
                     "\t\t\tchildren = (\n"
                     f"\t\t\t\t{src_group} /* MiniMusic */,\n"
                     f"\t\t\t\t{products_group} /* Products */,\n"
                     "\t\t\t);\n"
                     "\t\t\tsourceTree = \"<group>\";")

# Build phases
sources_phase = add_obj("phase:Sources", "PBXSourcesBuildPhase",
                        "\t\t\tisa = PBXSourcesBuildPhase;\n"
                        "\t\t\tbuildActionMask = 2147483647;\n"
                        "\t\t\tfiles = (\n" +
                        "\n".join(f"\t\t\t\t{x}," for x in swift_build_files) +
                        "\n\t\t\t);\n"
                        "\t\t\trunOnlyForDeploymentPostprocessing = 0;")

frameworks_phase = add_obj("phase:Frameworks", "PBXFrameworksBuildPhase",
                           "\t\t\tisa = PBXFrameworksBuildPhase;\n"
                           "\t\t\tbuildActionMask = 2147483647;\n"
                           "\t\t\tfiles = (\n\t\t\t);\n"
                           "\t\t\trunOnlyForDeploymentPostprocessing = 0;")

resources_phase = add_obj("phase:Resources", "PBXResourcesBuildPhase",
                          "\t\t\tisa = PBXResourcesBuildPhase;\n"
                          "\t\t\tbuildActionMask = 2147483647;\n"
                          "\t\t\tfiles = (\n" +
                          "\n".join(f"\t\t\t\t{x}," for x in res_build_files) +
                          "\n\t\t\t);\n"
                          "\t\t\trunOnlyForDeploymentPostprocessing = 0;")

common_target_settings = [
    'ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES = YES;',
    'ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;',
    'CLANG_ENABLE_MODULES = YES;',
    'CODE_SIGN_STYLE = Automatic;',
    'GENERATE_INFOPLIST_FILE = NO;',
    'INFOPLIST_FILE = MiniMusic/Info.plist;',
    'IPHONEOS_DEPLOYMENT_TARGET = 12.0;',
    'LD_RUNPATH_SEARCH_PATHS = (\n\t\t\t\t"$(inherited)",\n\t\t\t\t"@executable_path/Frameworks",\n\t\t\t);',
    'PRODUCT_BUNDLE_IDENTIFIER = com.minimusic.ios12;',
    'PRODUCT_NAME = "$(TARGET_NAME)";',
    'SWIFT_VERSION = 5.0;',
    'TARGETED_DEVICE_FAMILY = "1,2";',
]

debug_target_extra = ['DEBUG_INFORMATION_FORMAT = dwarf;', 'ONLY_ACTIVE_ARCH = YES;', 'SWIFT_OPTIMIZATION_LEVEL = "-Onone";', 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;']
release_target_extra = ['DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";', 'ENABLE_NS_ASSERTIONS = NO;', 'SWIFT_COMPILATION_MODE = wholemodule;']

common_project_settings = [
    'ALWAYS_SEARCH_USER_PATHS = NO;',
    'CLANG_ENABLE_MODULES = YES;',
    'CLANG_ENABLE_OBJC_ARC = YES;',
    'IPHONEOS_DEPLOYMENT_TARGET = 12.0;',
    'SDKROOT = iphoneos;',
]
debug_proj_extra = ['DEBUG_INFORMATION_FORMAT = dwarf;', 'ENABLE_TESTABILITY = YES;', 'GCC_OPTIMIZATION_LEVEL = 0;', 'SWIFT_OPTIMIZATION_LEVEL = "-Onone";']
release_proj_extra = ['DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";', 'ENABLE_NS_ASSERTIONS = NO;', 'SWIFT_COMPILATION_MODE = wholemodule;', 'VALIDATE_PRODUCT = YES;']


def config_body(config_name: str, settings: list) -> str:
    return (f"\t\t\tisa = XCBuildConfiguration;\n"
            f"\t\t\tbuildSettings = {{\n"
            + "\n".join("\t\t\t\t" + s for s in settings) +
            f"\n\t\t\t}};\n"
            f"\t\t\tname = {config_name};")


proj_debug_cfg = add_obj("cfg:proj:Debug", "XCBuildConfiguration", config_body("Debug", common_project_settings + debug_proj_extra))
proj_release_cfg = add_obj("cfg:proj:Release", "XCBuildConfiguration", config_body("Release", common_project_settings + release_proj_extra))
target_debug_cfg = add_obj("cfg:target:Debug", "XCBuildConfiguration", config_body("Debug", common_target_settings + debug_target_extra))
target_release_cfg = add_obj("cfg:target:Release", "XCBuildConfiguration", config_body("Release", common_target_settings + release_target_extra))


def cfg_list_body(cfgs: list) -> str:
    return ("\t\t\tisa = XCConfigurationList;\n"
            "\t\t\tbuildConfigurations = (\n" +
            "\n".join(f"\t\t\t\t{c}," for c in cfgs) +
            "\n\t\t\t);\n"
            "\t\t\tdefaultConfigurationIsVisible = 0;\n"
            "\t\t\tdefaultConfigurationName = Release;")


proj_cfg_list = add_obj("cfglist:proj", "XCConfigurationList", cfg_list_body([proj_debug_cfg, proj_release_cfg]))
target_cfg_list = add_obj("cfglist:target", "XCConfigurationList", cfg_list_body([target_debug_cfg, target_release_cfg]))

target_uuid = add_obj("target:MiniMusic", "PBXNativeTarget",
                      "\t\t\tisa = PBXNativeTarget;\n"
                      f"\t\t\tbuildConfigurationList = {target_cfg_list} /* Build configuration list for PBXNativeTarget \"MiniMusic\" */;\n"
                      "\t\t\tbuildPhases = (\n"
                      f"\t\t\t\t{sources_phase} /* Sources */,\n"
                      f"\t\t\t\t{frameworks_phase} /* Frameworks */,\n"
                      f"\t\t\t\t{resources_phase} /* Resources */,\n"
                      "\t\t\t);\n"
                      "\t\t\tbuildRules = (\n\t\t\t);\n"
                      "\t\t\tdependencies = (\n\t\t\t);\n"
                      "\t\t\tname = MiniMusic;\n"
                      "\t\t\tproductName = MiniMusic;\n"
                      f"\t\t\tproductReference = {app_product_ref} /* MiniMusic.app */;\n"
                      "\t\t\tproductType = \"com.apple.product-type.application\";")

project_uuid = add_obj("project:root", "PBXProject",
                       "\t\t\tisa = PBXProject;\n"
                       "\t\t\tattributes = {\n"
                       "\t\t\t\tLastUpgradeCheck = 1200;\n"
                       "\t\t\t\tORGANIZATIONNAME = MiniMusic;\n"
                       "\t\t\t\tTargetAttributes = {\n"
                       f"\t\t\t\t\t{target_uuid} = {{\n"
                       "\t\t\t\t\t\tCreatedOnToolsVersion = 12.0;\n"
                       "\t\t\t\t\t};\n"
                       "\t\t\t\t};\n"
                       "\t\t\t};\n"
                       f"\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject \"MiniMusic\" */;\n"
                       "\t\t\tcompatibilityVersion = \"Xcode 9.3\";\n"
                       "\t\t\tdevelopmentRegion = en;\n"
                       "\t\t\thasScannedForEncodings = 0;\n"
                       "\t\t\tknownRegions = (\n"
                       "\t\t\t\ten,\n"
                       "\t\t\t\tBase,\n"
                       "\t\t\t\t\"zh-Hans\",\n"
                       "\t\t\t);\n"
                       f"\t\t\tmainGroup = {main_group};\n"
                       f"\t\t\tproductRefGroup = {products_group} /* Products */;\n"
                       "\t\t\tprojectDirPath = \"\";\n"
                       "\t\t\tprojectRoot = \"\";\n"
                       "\t\t\ttargets = (\n"
                       f"\t\t\t\t{target_uuid} /* MiniMusic */,\n"
                       "\t\t\t);")

lines = [
    "// !$*UTF8*$!",
    "{",
    "\tarchiveVersion = 1;",
    "\tclasses = {",
    "\t};",
    "\tobjectVersion = 50;",
    "\tobjects = {",
    "",
]

order = ["PBXBuildFile", "PBXFileReference", "PBXFrameworksBuildPhase", "PBXGroup", "PBXNativeTarget",
         "PBXProject", "PBXResourcesBuildPhase", "PBXSourcesBuildPhase", "XCBuildConfiguration", "XCConfigurationList"]

for isa in order:
    group_objs = sorted([(u, body) for u, (t, body) in objects.items() if t == isa], key=lambda x: x[0])
    if not group_objs:
        continue
    lines.append(f"/* Begin {isa} section */")
    for u, body in group_objs:
        lines.append(f"\t\t{u} = {{")
        lines.append(body)
        lines.append("\t\t};")
    lines.append(f"/* End {isa} section */")
    lines.append("")

lines.extend([
    "\t};",
    f"\trootObject = {project_uuid} /* Project object */;",
    "}",
    "",
])

os.makedirs(XCODEPROJ, exist_ok=True)
out_path = os.path.join(XCODEPROJ, "project.pbxproj")
with open(out_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))

print(f"Wrote {out_path} ({len(objects)} objects, root={project_uuid}, target={target_uuid})")

# Write shared scheme with matching target UUID
scheme_dir = os.path.join(XCODEPROJ, "xcshareddata", "xcschemes")
os.makedirs(scheme_dir, exist_ok=True)
scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1200"
   version = "1.3">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_uuid}"
               BuildableName = "MiniMusic.app"
               BlueprintName = "MiniMusic"
               ReferencedContainer = "container:MiniMusic.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_uuid}"
            BuildableName = "MiniMusic.app"
            BlueprintName = "MiniMusic"
            ReferencedContainer = "container:MiniMusic.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_uuid}"
            BuildableName = "MiniMusic.app"
            BlueprintName = "MiniMusic"
            ReferencedContainer = "container:MiniMusic.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
with open(os.path.join(scheme_dir, "MiniMusic.xcscheme"), "w", encoding="utf-8") as f:
    f.write(scheme)

print("Wrote shared scheme MiniMusic.xcscheme")
