cmake_minimum_required(VERSION 3.5.0)
project(filmviewer_napi)

add_library(filmviewer_napi SHARED napi_init.cpp film_negative_processor.cpp)
target_compile_features(filmviewer_napi PRIVATE cxx_std_17)
# Keep preview conversion optimized in debug without overriding toolchain flags.
set_source_files_properties(film_negative_processor.cpp PROPERTIES COMPILE_OPTIONS "-O2")
target_link_libraries(filmviewer_napi PRIVATE libace_napi.z.so libpixelmap.so)
