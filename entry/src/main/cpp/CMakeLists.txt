cmake_minimum_required(VERSION 3.5.0)
project(filmviewer_napi)

add_library(filmviewer_napi SHARED
    napi_init.cpp
    film_negative_processor.cpp
)

target_include_directories(filmviewer_napi PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

target_link_libraries(filmviewer_napi PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
)
