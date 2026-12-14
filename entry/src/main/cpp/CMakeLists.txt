cmake_minimum_required(VERSION 3.5.0)
project(filmviewer_napi)

add_library(filmviewer_napi SHARED
    napi_init.cpp
    film_negative_processor.cpp
)

target_include_directories(filmviewer_napi PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

# ── 强制开启优化 ────────────────────────────────────────────
# hvigor 的 debug 构建会以 CMAKE_BUILD_TYPE=Debug 传入 -O0 -g，
# NEON 内建函数与查表循环在 -O0 下几乎等同于逐字节标量执行：
# 实测 960×720 的 NV21→RGBA 耗时 47–86ms，负片预览被压到约 9fps。
# 这里把 Debug 的优化级别改写为 -O2（保留 -g 便于调试），
# 同一份源码优化后仅需 2–3ms，帧率可回到相机出帧上限。
# FORCE 是必须的：CMakeCache 里已有该变量，普通 set 不会生效。
set(CMAKE_CXX_FLAGS_DEBUG "-O2 -g" CACHE STRING "debug flags with optimization" FORCE)
set(CMAKE_C_FLAGS_DEBUG "-O2 -g" CACHE STRING "debug flags with optimization" FORCE)
set(CMAKE_CXX_FLAGS_RELEASE "-O2 -DNDEBUG" CACHE STRING "release flags" FORCE)

# 目标级再声明一次，确保任何构建类型下都带优化，且开启 NEON 向量化
target_compile_options(filmviewer_napi PRIVATE -O2)

target_link_libraries(filmviewer_napi PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
)
