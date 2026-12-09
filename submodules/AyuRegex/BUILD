load("@rules_cc//cc:objc_library.bzl", "objc_library")

objc_library(
    name = "AyuRegex",
    module_name = "AyuRegex",
    enable_modules = True,
    srcs = ["Sources/AyuRegex.c"],
    hdrs = ["PublicHeaders/AyuRegex.h"],
    includes = ["PublicHeaders"],
    sdk_dylibs = ["libicucore"],
    visibility = ["//submodules/TelegramCore:__pkg__"],
)
