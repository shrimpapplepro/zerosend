#
# SPDX-License-Identifier: MIT
#
# Regression tests for cmake/device-binary-check.cmake, the guard that keeps a
# macOS/x86 daemon out of the CardputerZero .deb. Run from anywhere:
#   cmake -P tests/packaging/test-device-binary-check.cmake
# Optionally also check real packages (any host, no dpkg needed):
#   cmake -DGOOD_DEB=<linux arm64 .deb> -DBAD_DEB=<.deb with a Mach-O daemon> -P ...

cmake_minimum_required(VERSION 3.19)
get_filename_component(here "${CMAKE_CURRENT_LIST_FILE}" DIRECTORY)
get_filename_component(root "${here}/../.." ABSOLUTE)
set(checker "${root}/cmake/device-binary-check.cmake")
set(fx "${here}/fixtures")
include("${checker}")

set(failures 0)
set(passes 0)
macro(fail msg)
    message(SEND_ERROR "FAIL: ${msg}")
    math(EXPR failures "${failures} + 1")
endmacro()
macro(ok)
    math(EXPR passes "${passes} + 1")
endmacro()

# --- single-file classification -------------------------------------------
foreach(name linux-aarch64-pie linux-aarch64-exec linux-aarch64-gnu-abi)
    zerosend_elf_aarch64_problem("${fx}/${name}.bin" why)
    if(why)
        fail("${name} should be accepted, got: ${why}")
    else()
        ok()
    endif()
endforeach()

# name -> substring the reason must contain
set(rejects
    "macos-arm64-macho|Mach-O"
    "macos-universal|Mach-O"
    "linux-x86_64|x86-64"
    "linux-armhf-elf32|32-bit"
    "aarch64-big-endian|big-endian"
    "freebsd-aarch64|OS/ABI"
    "aarch64-relocatable|not an executable"
    "windows-pe|PE"
    "shell-script|not an ELF"
    "truncated-elf|too small"
    "does-not-exist|missing")
foreach(entry IN LISTS rejects)
    string(REPLACE "|" ";" parts "${entry}")
    list(GET parts 0 name)
    list(GET parts 1 expect)
    zerosend_elf_aarch64_problem("${fx}/${name}.bin" why)
    if(NOT why)
        fail("${name} should be rejected")
    elseif(NOT why MATCHES "${expect}")
        fail("${name}: reason '${why}' does not mention '${expect}'")
    else()
        ok()
    endif()
endforeach()

# --- script mode, as the build and cpack run it (exit code matters) --------
string(RANDOM LENGTH 8 tag)
set(work "${CMAKE_CURRENT_BINARY_DIR}/device-check-test-${tag}")
if(DEFINED ENV{TMPDIR} AND IS_DIRECTORY "$ENV{TMPDIR}")
    set(work "$ENV{TMPDIR}/device-check-test-${tag}")
endif()

function(run_check expect_ok label out_needle)
    execute_process(COMMAND "${CMAKE_COMMAND}" ${ARGN} -P "${checker}"
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    set(all "${out}${err}")
    if(expect_ok AND NOT rc EQUAL 0)
        message(SEND_ERROR "FAIL: ${label}: expected success, rc=${rc}\n${all}")
        set(bad 1)
    elseif(NOT expect_ok AND rc EQUAL 0)
        message(SEND_ERROR "FAIL: ${label}: expected failure, got rc=0\n${all}")
        set(bad 1)
    elseif(out_needle AND NOT all MATCHES "${out_needle}")
        message(SEND_ERROR "FAIL: ${label}: output lacks '${out_needle}'\n${all}")
        set(bad 1)
    else()
        set(bad 0)
    endif()
    set(run_bad ${bad} PARENT_SCOPE)
endfunction()
macro(expect expect_ok label needle)
    run_check(${expect_ok} "${label}" "${needle}" ${ARGN})
    if(run_bad)
        math(EXPR failures "${failures} + 1")
    else()
        ok()
    endif()
endmacro()

expect(TRUE "CHECK_FILES good daemon" ""
    "-DCHECK_FILES=${fx}/linux-aarch64-pie.bin")
# The 2026-11-23 regression: the macOS simulator daemon passed as the prebuilt.
expect(FALSE "CHECK_FILES Mach-O daemon" "Mach-O"
    "-DCHECK_FILES=${fx}/macos-arm64-macho.bin")
expect(FALSE "CHECK_FILES x86-64 daemon" "x86-64"
    "-DCHECK_FILES=${fx}/linux-x86_64.bin")
expect(FALSE "CHECK_FILES one bad among good" "macos-arm64-macho"
    "-DCHECK_FILES=${fx}/linux-aarch64-pie.bin|${fx}/macos-arm64-macho.bin")

# Staged package trees, laid out like CPack's DEB staging dir.
set(req "usr/bin/zerosend|usr/lib/zerosend/zerosend-daemon")
function(make_tree dir gui daemon)
    file(REMOVE_RECURSE "${dir}")
    file(MAKE_DIRECTORY "${dir}/usr/bin" "${dir}/usr/lib/zerosend" "${dir}/usr/share/zerosend")
    file(COPY_FILE "${gui}" "${dir}/usr/bin/zerosend")
    if(daemon)
        file(COPY_FILE "${daemon}" "${dir}/usr/lib/zerosend/zerosend-daemon")
    endif()
    file(WRITE "${dir}/usr/share/zerosend/README.md" "not a binary\n")
    file(COPY_FILE "${fx}/shell-script.bin" "${dir}/usr/share/zerosend/helper.sh")
endfunction()

make_tree("${work}/good" "${fx}/linux-aarch64-pie.bin" "${fx}/linux-aarch64-pie.bin")
expect(TRUE "tree: Linux AArch64 GUI + daemon" "" "-DCHECK_TREE=${work}/good" "-DREQUIRE=${req}")

make_tree("${work}/macho" "${fx}/linux-aarch64-pie.bin" "${fx}/macos-arm64-macho.bin")
expect(FALSE "tree: Mach-O daemon" "zerosend-daemon: a Mach-O" "-DCHECK_TREE=${work}/macho" "-DREQUIRE=${req}")

make_tree("${work}/x86" "${fx}/linux-aarch64-pie.bin" "${fx}/linux-x86_64.bin")
expect(FALSE "tree: x86-64 daemon" "x86-64" "-DCHECK_TREE=${work}/x86" "-DREQUIRE=${req}")

make_tree("${work}/macgui" "${fx}/macos-arm64-macho.bin" "${fx}/linux-aarch64-pie.bin")
expect(FALSE "tree: Mach-O GUI" "bin/zerosend: a Mach-O" "-DCHECK_TREE=${work}/macgui" "-DREQUIRE=${req}")

make_tree("${work}/nodaemon" "${fx}/linux-aarch64-pie.bin" "")
expect(FALSE "tree: daemon missing" "zerosend-daemon: missing" "-DCHECK_TREE=${work}/nodaemon" "-DREQUIRE=${req}")

make_tree("${work}/stray" "${fx}/linux-aarch64-pie.bin" "${fx}/linux-aarch64-pie.bin")
file(COPY_FILE "${fx}/macos-universal.bin" "${work}/stray/usr/share/zerosend/tool")
expect(FALSE "tree: stray Mach-O outside the known paths" "share/zerosend/tool" "-DCHECK_TREE=${work}/stray" "-DREQUIRE=${req}")

file(REMOVE_RECURSE "${work}")

# --- real packages, when given -------------------------------------------
if(GOOD_DEB)
    expect(TRUE "deb: ${GOOD_DEB}" "" "-DCHECK_DEB=${GOOD_DEB}" "-DREQUIRE=${req}")
endif()
if(BAD_DEB)
    expect(FALSE "deb: ${BAD_DEB}" "zerosend-daemon: a Mach-O" "-DCHECK_DEB=${BAD_DEB}" "-DREQUIRE=${req}")
endif()

if(failures GREATER 0)
    message(FATAL_ERROR "${failures} failed, ${passes} passed")
endif()
message(STATUS "device-binary-check: all ${passes} checks passed")
