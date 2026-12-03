# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(niraN LANGUAGES CXX)

# Xray Core is pinned and checksum-verified by the bootstrap script. A clean
# checkout can therefore be built with the standard Flutter commands without
# committing a third-party executable to Git.
set(NIRAN_XRAY_VERSION "v26.11.9")
set(NIRAN_XRAY_EXE "${CMAKE_CURRENT_SOURCE_DIR}/xray/bin/xray-${NIRAN_XRAY_VERSION}.exe")
set(NIRAN_XRAY_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/xray/bin/LICENSE")
set(NIRAN_WINTUN_DLL "${CMAKE_CURRENT_SOURCE_DIR}/xray/bin/wintun.dll")
set(NIRAN_WINTUN_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/xray/bin/WINTUN_LICENSE.txt")
set(NIRAN_SINGBOX_VERSION "1.14.6")
set(NIRAN_SINGBOX_EXE "${CMAKE_CURRENT_SOURCE_DIR}/sing-box/bin/sing-box-v${NIRAN_SINGBOX_VERSION}.exe")
set(NIRAN_SINGBOX_CRONET "${CMAKE_CURRENT_SOURCE_DIR}/sing-box/bin/libcronet.dll")
set(NIRAN_SINGBOX_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/sing-box/bin/LICENSE")
if(NOT EXISTS "${NIRAN_XRAY_EXE}")
  execute_process(
    COMMAND powershell.exe -NoProfile -ExecutionPolicy Bypass
      -File "${CMAKE_CURRENT_SOURCE_DIR}/../tool/download_xray.ps1"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/.."
    RESULT_VARIABLE NIRAN_XRAY_DOWNLOAD_RESULT
  )
  if(NOT NIRAN_XRAY_DOWNLOAD_RESULT EQUAL 0 OR NOT EXISTS "${NIRAN_XRAY_EXE}")
    message(FATAL_ERROR "Unable to provision the pinned Xray Core. Run tool/download_xray.ps1 and retry.")
  endif()
endif()
if(NOT EXISTS "${NIRAN_WINTUN_DLL}")
  execute_process(
    COMMAND powershell.exe -NoProfile -ExecutionPolicy Bypass
      -File "${CMAKE_CURRENT_SOURCE_DIR}/../tool/download_wintun.ps1"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/.."
    RESULT_VARIABLE NIRAN_WINTUN_DOWNLOAD_RESULT
  )
  if(NOT NIRAN_WINTUN_DOWNLOAD_RESULT EQUAL 0 OR NOT EXISTS "${NIRAN_WINTUN_DLL}")
    message(FATAL_ERROR "Unable to provision pinned Wintun. Run tool/download_wintun.ps1 and retry.")
  endif()
endif()
if(NOT EXISTS "${NIRAN_SINGBOX_EXE}" OR NOT EXISTS "${NIRAN_SINGBOX_CRONET}")
  execute_process(
    COMMAND powershell.exe -NoProfile -ExecutionPolicy Bypass
      -File "${CMAKE_CURRENT_SOURCE_DIR}/../tool/download_sing_box.ps1"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/.."
    RESULT_VARIABLE NIRAN_SINGBOX_DOWNLOAD_RESULT
  )
  if(NOT NIRAN_SINGBOX_DOWNLOAD_RESULT EQUAL 0 OR
     NOT EXISTS "${NIRAN_SINGBOX_EXE}" OR
     NOT EXISTS "${NIRAN_SINGBOX_CRONET}")
    message(FATAL_ERROR "Unable to provision pinned sing-box. Run tool/download_sing_box.ps1 and retry.")
  endif()
endif()

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "niraN")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

# Keep the portable ZIP self-contained on clean Windows 10/11 systems. The
# runner links against the MSVC runtime, so redistribute the app-local release
# DLLs instead of requiring users to install the VC++ Redistributable first.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS_SKIP_WARNINGS TRUE)
set(CMAKE_INSTALL_UCRT_LIBRARIES FALSE)
# Flutter uses a generator expression as its in-place install prefix. Prevent
# the module's default relative `bin` install rule and install the discovered
# app-local DLLs through Flutter's evaluated bundle destination below.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS_SKIP TRUE)
include(InstallRequiredSystemLibraries)
if(CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS)
  install(PROGRAMS ${CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS}
    DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
endif()

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${NIRAN_XRAY_EXE}" DESTINATION "${CMAKE_INSTALL_PREFIX}/xray"
  RENAME "xray.exe" COMPONENT Runtime)
install(FILES "${NIRAN_WINTUN_DLL}" DESTINATION "${CMAKE_INSTALL_PREFIX}/xray"
  COMPONENT Runtime)
install(FILES "${NIRAN_SINGBOX_EXE}" DESTINATION "${CMAKE_INSTALL_PREFIX}/sing-box"
  RENAME "sing-box.exe" COMPONENT Runtime)
install(FILES "${NIRAN_SINGBOX_CRONET}" DESTINATION "${CMAKE_INSTALL_PREFIX}/sing-box"
  COMPONENT Runtime)
install(FILES
  "${CMAKE_CURRENT_SOURCE_DIR}/../README.md"
  "${CMAKE_CURRENT_SOURCE_DIR}/../SECURITY.md"
  "${CMAKE_CURRENT_SOURCE_DIR}/../THIRD_PARTY_NOTICES.md"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)
if(EXISTS "${NIRAN_XRAY_LICENSE}")
  install(FILES "${NIRAN_XRAY_LICENSE}" DESTINATION "${CMAKE_INSTALL_PREFIX}/xray"
    COMPONENT Runtime)
endif()
if(EXISTS "${NIRAN_WINTUN_LICENSE}")
  install(FILES "${NIRAN_WINTUN_LICENSE}" DESTINATION "${CMAKE_INSTALL_PREFIX}/xray"
    COMPONENT Runtime)
endif()
if(EXISTS "${NIRAN_SINGBOX_LICENSE}")
  install(FILES "${NIRAN_SINGBOX_LICENSE}" DESTINATION "${CMAKE_INSTALL_PREFIX}/sing-box"
    COMPONENT Runtime)
endif()

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# Aether and its helpers must come from the locally verified secure runtime.
set(NIRAN_AETHER_DIR "${CMAKE_CURRENT_SOURCE_DIR}/aether/bin")
if(NOT EXISTS "${NIRAN_AETHER_DIR}/aether.exe" OR NOT EXISTS "${NIRAN_AETHER_DIR}/runtime-manifest.json")
  message(FATAL_ERROR "Verified secure Aether runtime missing; run tool/build_aether_windows.ps1 -Stage first.")
endif()
install(DIRECTORY "${NIRAN_AETHER_DIR}/" DESTINATION "${CMAKE_INSTALL_PREFIX}/aether" COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../tool/aether-windows-https-peer.patch"
  "${CMAKE_CURRENT_SOURCE_DIR}/../tool/build_aether_windows.ps1"
  "${CMAKE_CURRENT_SOURCE_DIR}/../tool/download_aether.ps1"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/aether/source-patches" COMPONENT Runtime)
