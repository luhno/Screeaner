cmake_minimum_required(VERSION 3.20)
project(screeaner_pyrowave CXX C)
set(CMAKE_CXX_STANDARD 14)

# PYROWAVE_DIR is passed by Gradle (android/third_party/pyrowave).
include(${CMAKE_CURRENT_SOURCE_DIR}/pyrowave_core.cmake)

add_library(screeaner_pyrowave SHARED pyrowave_jni.cpp)
target_link_libraries(screeaner_pyrowave PRIVATE pyrowave-c log)
