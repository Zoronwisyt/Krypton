SDK := iphoneos
CC := xcrun --sdk $(SDK) clang++
ARCH := -arch arm64
MIN_IOS := -miphoneos-version-min=14.4
CXXFLAGS := $(ARCH) $(MIN_IOS) -std=c++20 -fobjc-arc -fobjc-weak -O2 -Wall -Wextra -Isrc
LDFLAGS := $(ARCH) $(MIN_IOS) -dynamiclib -install_name @rpath/KryptonOverhaul.dylib \
	-framework Foundation \
	-framework UIKit \
	-framework QuartzCore \
	-framework Metal \
	-framework MetalKit \
	-framework AVFoundation \
	-framework CoreVideo \
	-framework CoreMedia \
	-framework CoreGraphics

BUILD_DIR := build
TARGET := $(BUILD_DIR)/KryptonOverhaul.dylib

SRCS := $(wildcard src/*.mm)
OBJS := $(patsubst src/%.mm,$(BUILD_DIR)/%.o,$(SRCS))

.PHONY: all clean

all: $(TARGET)

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/%.o: src/%.mm | $(BUILD_DIR)
	$(CC) $(CXXFLAGS) -c $< -o $@

$(TARGET): $(OBJS)
	$(CC) $(OBJS) $(LDFLAGS) -o $@

clean:
	rm -rf $(BUILD_DIR)
