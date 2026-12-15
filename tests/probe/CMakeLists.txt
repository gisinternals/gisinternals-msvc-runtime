cmake_minimum_required(VERSION 3.21)

set(CMAKE_CONFIGURATION_TYPES Release CACHE STRING "Probe build configurations" FORCE)
project(vc14_probe LANGUAGES CXX)

if(NOT WIN32 OR NOT CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
    message(FATAL_ERROR "The VC14 probe requires Microsoft Visual C++ on Windows.")
endif()

add_executable(vc14-probe vc14-probe.cpp)
set_property(TARGET vc14-probe PROPERTY MSVC_RUNTIME_LIBRARY MultiThreadedDLL)
target_compile_features(vc14-probe PRIVATE cxx_std_17)
target_compile_definitions(vc14-probe PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX _WIN32_WINNT=0x0A00)
target_compile_options(vc14-probe PRIVATE /W4)
# Restrict the executable's static imports to the architecture's system DLL search path.
target_link_options(vc14-probe PRIVATE /DEPENDENTLOADFLAG:0x800)
target_link_libraries(vc14-probe PRIVATE Version)
