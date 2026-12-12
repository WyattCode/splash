# Runs the engine-sim binary SIM on every scenario it lists but those too long
# under a sanitizer, the ones dev/native.mk skips (ENGINE_SIM_SANITIZER_SKIPPED).
set(skipped
    sim/testRegrowthAfterABurstTakesOnlyCacheThatFreesNow
    sim/testChurnKeepsItsBoundsWhereLanesConvert)
execute_process(COMMAND ${SIM} --list OUTPUT_VARIABLE listed COMMAND_ERROR_IS_FATAL ANY)
string(REGEX REPLACE "\n+$" "" listed "${listed}")
string(REPLACE "\n" ";" scenarios "${listed}")
list(REMOVE_ITEM scenarios ${skipped})
list(LENGTH scenarios count)
if(count EQUAL 0)
  message(FATAL_ERROR "${SIM} lists no scenario")
endif()
message(STATUS "running ${count} scenarios")
list(JOIN scenarios "," filter)
execute_process(COMMAND ${SIM} --filter ${filter} COMMAND_ERROR_IS_FATAL ANY)
