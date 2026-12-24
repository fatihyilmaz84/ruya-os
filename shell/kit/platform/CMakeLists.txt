# RuyaPlatform (ADR-015 A3.1, Kit-4, RUY-1407): the Platform1 bindings an app imports, a QML module of
# its own beside RuyaKit in the runtime extension. Lifecycle, RomsManage and SavesManage, each a singleton with a D-Bus
# backend (the system bus) and a mock backend (RUYA_SERVICES, ServicesChoice.h), so an app's QML tests run
# offscreen. The only kit folder that may use QtDBus (scripts/lint-kit-boundary.ps1 rule d); RuyaKit
# never imports it and the shell uses none of the bindings, so only the kit's standalone build makes it.
# Every member follows one table, Platform1Members.h; tst_platform_contract compares it with the XML.
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Qml Quick DBus)

if(RUYAKIT_SHARED)
    qt_add_library(ruyaplatform SHARED)
else()
    qt_add_library(ruyaplatform STATIC)
endif()

qt_add_qml_module(ruyaplatform
    URI RuyaPlatform
    VERSION 0.1
    # Beside RuyaKit in the top build folder: one import path for both modules, as in the extension.
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/RuyaPlatform
    SOURCES
        Platform1Members.h
        DoorBackend.h
        DoorFile.h
        DBusDoorBackend.h DBusDoorBackend.cpp
        MockDoorConnection.h
        MockLifecycleBackend.h MockLifecycleBackend.cpp
        MockManagerDoor.h
        MockRomsManageBackend.h MockRomsManageBackend.cpp
        MockSavesManageBackend.h MockSavesManageBackend.cpp
        Lifecycle.h Lifecycle.cpp
        RomsManage.h RomsManage.cpp
        SavesManage.h SavesManage.cpp
        BoxArt.h BoxArt.cpp
        BoxArtLoader.h BoxArtLoader.cpp
        BoxArtProvider.h BoxArtProvider.cpp
)

# Visual Studio skips qmltyperegistrar on the first build after a header changed: a new member would stay
# "not found" in qmllint (the apps' test member lint) until a second build (RUY-1613; the kit's and the
# shell's modules have the same guard).
include(${CMAKE_CURRENT_SOURCE_DIR}/../../cmake/GuardStaleQmlTypes.cmake)
ruya_guard_stale_qmltypes(ruyaplatform CMAKELISTS "${CMAKE_CURRENT_LIST_FILE}"
    OUTPUTS "${CMAKE_CURRENT_BINARY_DIR}/ruyaplatform_qmltyperegistrations.cpp"
            "${CMAKE_BINARY_DIR}/RuyaPlatform/ruyaplatform.qmltypes")

# ServicesChoice.h, the transport rule every facade shares (RuyaKit's header; no link to RuyaKit).
target_include_directories(ruyaplatform PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/../src)
target_link_libraries(ruyaplatform PRIVATE Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::DBus)
# Beside the kit's library and tests (one folder per config), where a test executable finds it.
set_target_properties(ruyaplatform PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")

# Installed beside RuyaKit in the extension's tree (../CMakeLists.txt, RUY-1643): the library in lib/, the
# module in qml/RuyaPlatform/.
if(RUYAKIT_SHARED)
    install(TARGETS ruyaplatform LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
    install(TARGETS ruyaplatformplugin LIBRARY DESTINATION qml/RuyaPlatform RUNTIME DESTINATION qml/RuyaPlatform)
    install(FILES "${CMAKE_BINARY_DIR}/RuyaPlatform/qmldir" "${CMAKE_BINARY_DIR}/RuyaPlatform/ruyaplatform.qmltypes" DESTINATION qml/RuyaPlatform)
endif()

if(RUYAKIT_SHARED AND RUYAKIT_BUILD_TESTS)
    # The plugin beside its qmldir in every generator (as RuyaKit's).
    set_target_properties(ruyaplatformplugin PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/RuyaPlatform>"
        LIBRARY_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/RuyaPlatform>")
    find_package(Qt6 REQUIRED COMPONENTS QuickTest Test)

    # The bindings as an app's offscreen tests use them: loaded from the import path, mock backends
    # (RUYA_SERVICES=mock). Each tst_*.qml of tests/ runs in a fresh engine (fresh singletons).
    qt_add_executable(tst_ruyaplatform tests/tst_ruyaplatform.cpp)
    target_link_libraries(tst_ruyaplatform PRIVATE Qt6::Quick Qt6::QuickTest)
    target_include_directories(tst_ruyaplatform PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/../testsupport)     # BindingLoops.h
    target_compile_definitions(tst_ruyaplatform PRIVATE
        QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests"
        RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    set_target_properties(tst_ruyaplatform PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    add_dependencies(tst_ruyaplatform ruyaplatformplugin)
    add_test(NAME ruyaplatform COMMAND tst_ruyaplatform)

    # The contract: the member table against api/dbus/org.ruyaos.Platform1.xml (QXmlStreamReader, never
    # the private QDBusIntrospection, A2.1) and the facades' meta-objects against the table.
    qt_add_executable(tst_platform_contract tests/tst_platform_contract.cpp)
    target_link_libraries(tst_platform_contract PRIVATE Qt6::Qml Qt6::Test)
    target_include_directories(tst_platform_contract PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
    target_compile_definitions(tst_platform_contract PRIVATE
        RUYA_PLATFORM1_XML="${CMAKE_CURRENT_SOURCE_DIR}/../../../api/dbus/org.ruyaos.Platform1.xml"
        RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    set_target_properties(tst_platform_contract PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    add_dependencies(tst_platform_contract ruyaplatformplugin)
    add_test(NAME platform_contract COMMAND tst_platform_contract)

    # The box art's loader, cache and checks against a door the test plays (RUY-1800). They are private to the
    # module, so the test compiles them.
    qt_add_executable(tst_boxart tests/tst_boxart.cpp BoxArt.h BoxArt.cpp BoxArtLoader.h BoxArtLoader.cpp DoorFile.h)
    target_link_libraries(tst_boxart PRIVATE Qt6::Gui Qt6::Test)
    target_include_directories(tst_boxart PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
    set_target_properties(tst_boxart PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    add_test(NAME boxart COMMAND tst_boxart)

    # The same loader over a real bus with real fds: the binding against a stand-in door, on a dbus-daemon of the
    # test's own. Linux only (CI's kit step; the mock cannot see what libdbus does with fds).
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
        qt_add_executable(tst_artbus tests/tst_artbus.cpp BoxArt.h BoxArt.cpp BoxArtLoader.h BoxArtLoader.cpp DoorFile.h
            DoorBackend.h DBusDoorBackend.h DBusDoorBackend.cpp Platform1Members.h)
        target_link_libraries(tst_artbus PRIVATE Qt6::DBus Qt6::Gui Qt6::Test)
        target_include_directories(tst_artbus PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/../src)
        set_target_properties(tst_artbus PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
        add_test(NAME artbus COMMAND tst_artbus)
    endif()
endif()
