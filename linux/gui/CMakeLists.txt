cmake_minimum_required(VERSION 3.21)
project(SavageModPlayerDesktop LANGUAGES CXX)
file(STRINGS "../../VERSION" SAVAGE_VERSION LIMIT_COUNT 1)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Widgets Qml Quick QuickControls2 Network Multimedia LinguistTools)
if(WIN32)
    set(windows "${CMAKE_CURRENT_SOURCE_DIR}/../../windows")
    qt_add_executable(savage-mod-player WIN32 main.cpp VideoRenderer.cpp MediaControls.h UpdateController.h
        "${windows}/Savage.rc" "${windows}/gui/WindowsGui.cpp" "${windows}/gui/MediaControls.cpp" "${windows}/update/UpdateController.cpp")
    target_include_directories(savage-mod-player PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" "${windows}/gui" "${windows}")
    target_link_options(savage-mod-player PRIVATE "/MANIFESTINPUT:${windows}/application.manifest")
    target_compile_definitions(savage-mod-player PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
    target_compile_options(savage-mod-player PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:/utf-8;/bigobj>")
    target_link_libraries(savage-mod-player PRIVATE dwmapi runtimeobject windowsapp ole32 shell32)
else()
    find_package(Qt6 REQUIRED COMPONENTS DBus)
    qt_add_executable(savage-mod-player main.cpp VideoRenderer.cpp MediaControls.cpp UpdateController.cpp)
    target_link_libraries(savage-mod-player PRIVATE Qt6::DBus)
endif()
qt_add_translations(savage-mod-player TS_FILES translations/savage_en.ts RESOURCE_PREFIX "/i18n")
target_compile_definitions(savage-mod-player PRIVATE SAVAGE_VERSION="${SAVAGE_VERSION}")
target_link_libraries(savage-mod-player PRIVATE Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Qml Qt6::Quick Qt6::QuickControls2 Qt6::Network)
qt_add_resources(savage-mod-player interface PREFIX "/" FILES
    Main.qml
    AboutDialog.qml BatchExportDialog.qml CollectionImportDialog.qml CollectionTransferDialog.qml
    LibraryFiltersDialog.qml MarkerDialog.qml ModuleInspectorDialog.qml SampleInspectorDialog.qml
    SavedPlaylistsDialog.qml SettingsDialog.qml SleepTimerDialog.qml TrackQueueDialog.qml
    TrackSettingsDialog.qml UpdateDialog.qml VideoExportDialog.qml WAVExportDialog.qml
    NoteRainWindow.qml
    PlayerButton.qml PlayerIcon.qml PlayerCheckBox.qml PlayerSlider.qml ChannelTag.qml
    MarqueeLabel.qml ScopeView.qml TrackerView.qml NoteRain.qml SampleWaveform.qml
    InstrumentDetails.qml FormButton.qml FormCombo.qml CompactDashboard.qml)
qt_add_resources(savage-mod-player desktopFonts PREFIX "/" FILES
    fonts/Geist-Regular.otf fonts/Geist-Medium.otf fonts/Geist-SemiBold.otf fonts/Geist-Bold.otf
    fonts/GeistMono-Regular.otf fonts/GeistMono-SemiBold.otf)
install(FILES fonts/Geist-OFL.txt DESTINATION share/doc/savage-mod-player/licenses)
install(TARGETS savage-mod-player RUNTIME DESTINATION bin)
qt_add_resources(savage-mod-player applicationIcon PREFIX "/" BASE "../../src" FILES "../../src/AppIcon.png")

configure_file("../../VERSION" "${CMAKE_CURRENT_BINARY_DIR}/VERSION" COPYONLY)
include(CTest)
if(BUILD_TESTING)
    add_executable(savage-wav-export-folder-tests ../../Tests/qt_export_folder_tests.cpp)
    target_include_directories(savage-wav-export-folder-tests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    target_link_libraries(savage-wav-export-folder-tests PRIVATE Qt6::Core)
    if(MSVC)
        target_compile_options(savage-wav-export-folder-tests PRIVATE /utf-8)
    endif()
    add_test(NAME wav-export-folder COMMAND savage-wav-export-folder-tests
        "${CMAKE_CURRENT_SOURCE_DIR}/../../Tests/wav_export_folder_names.json")
endif()

if(WIN32)
    if(BUILD_TESTING)
        add_executable(savage-windows-engine-job-tests ../../Tests/windows_engine_job_tests.cpp
            "${windows}/gui/WindowsGui.cpp")
        target_include_directories(savage-windows-engine-job-tests PRIVATE "${windows}/gui")
        target_compile_definitions(savage-windows-engine-job-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
        target_compile_options(savage-windows-engine-job-tests PRIVATE /utf-8)
        target_link_libraries(savage-windows-engine-job-tests PRIVATE Qt6::Core Qt6::Gui dwmapi shell32 ole32)
        add_test(NAME windows-engine-job COMMAND savage-windows-engine-job-tests)
        set_tests_properties(windows-engine-job PROPERTIES TIMEOUT 20)
    endif()
    return()
endif()

foreach(helper update.py install.py)
    configure_file("../${helper}" "${CMAKE_CURRENT_BINARY_DIR}/${helper}" COPYONLY)
endforeach()
configure_file("../../config/sparkle-public-key.txt" "${CMAKE_CURRENT_BINARY_DIR}/update-public-key.txt" COPYONLY)

if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_executable(savage-update-tests ../../Tests/qt_update_tests.cpp UpdateController.cpp)
    target_include_directories(savage-update-tests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    target_link_libraries(savage-update-tests PRIVATE Qt6::Core Qt6::Test)
    add_test(NAME updater-process COMMAND savage-update-tests)
endif()

configure_file("../licenses/Swift-LICENSE.txt" "${CMAKE_CURRENT_BINARY_DIR}/Swift-LICENSE.txt" COPYONLY)
