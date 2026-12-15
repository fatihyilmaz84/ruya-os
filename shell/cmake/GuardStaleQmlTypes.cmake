# ruya_guard_stale_qmltypes(<target> CMAKELISTS <file> OUTPUTS <registrations.cpp> <name.qmltypes>)
#
# Every QML module of a C++ library built with a Visual Studio generator needs this guard (T-116, RUY-1613):
# the generator skips qmltyperegistrar on the first build after a header changed, so a new type is "not
# defined", a new member "not found" in qmllint (the qmltypes file stayed the one before) and a removed
# type breaks the compile. It makes a build step before <target> that deletes the two registrar outputs
# when the module's CMakeLists or one of its headers is newer (InvalidateStaleQmlTypes.cmake). Other
# generators order the steps correctly, so this does nothing there. Call it after qt_add_qml_module.
#   CMAKELISTS: the CMakeLists.txt that lists the module (a type added, removed or renamed).
#   OUTPUTS:    absolute paths, the registrations .cpp first (the reference), then the .qmltypes.
include_guard(GLOBAL)

function(ruya_guard_stale_qmltypes target)
    cmake_parse_arguments(PARSE_ARGV 1 arg "" "CMAKELISTS" "OUTPUTS")
    if(NOT CMAKE_GENERATOR MATCHES "Visual Studio")
        return()
    endif()
    get_target_property(module_sources ${target} SOURCES)
    set(inputs "${arg_CMAKELISTS}")
    foreach(source IN LISTS module_sources)
        if(source MATCHES "\\.h$" AND NOT IS_ABSOLUTE "${source}")   # skip generated headers
            list(APPEND inputs "${CMAKE_CURRENT_SOURCE_DIR}/${source}")
        endif()
    endforeach()
    # The inputs go in a file written at configure time (which reruns when the CMakeLists changes):
    # on the command line, the shell's headers under a worktree's longer path passed cmd's 8191
    # characters (RUY-1492: "'D:' is not recognized", exit 255).
    set(inputs_file "${CMAKE_CURRENT_BINARY_DIR}/${target}_qmltypes_inputs.txt")
    list(JOIN inputs "|" inputs)
    file(WRITE "${inputs_file}" "${inputs}")
    list(JOIN arg_OUTPUTS "|" outputs)
    add_custom_target(${target}_invalidate_stale_qmltypes
        COMMAND ${CMAKE_COMMAND} "-DTARGET=${target}" "-DINPUTS_FILE=${inputs_file}" "-DOUTPUTS=${outputs}"
                -P "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/InvalidateStaleQmlTypes.cmake"
        VERBATIM)
    add_dependencies(${target} ${target}_invalidate_stale_qmltypes)
endfunction()
