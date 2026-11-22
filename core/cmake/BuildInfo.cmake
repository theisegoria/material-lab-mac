# Writes OUTPUT (a header defining MATERIAL_LAB_BUILD) from the git state of SOURCE, rewriting it only when it changes,
# so `material-lab --version` names the commit it was built from. Run at every build by the material_lab_build_info target.
set(build "unknown")
find_program(GIT_EXECUTABLE git)
if(GIT_EXECUTABLE)
  execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${SOURCE}" describe --always --dirty --abbrev=10
                  OUTPUT_VARIABLE describe OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET RESULT_VARIABLE describe_result)
  execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${SOURCE}" log -1 --format=%cs
                  OUTPUT_VARIABLE date OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(describe_result EQUAL 0 AND describe)
    set(build "${describe}")
    if(date)
      set(build "${build}, ${date}")
    endif()
  endif()
endif()
set(content "#define MATERIAL_LAB_BUILD \"${build}\"\n")
if(EXISTS "${OUTPUT}")
  file(READ "${OUTPUT}" previous)
endif()
if(NOT previous STREQUAL content)
  file(WRITE "${OUTPUT}" "${content}")
endif()
