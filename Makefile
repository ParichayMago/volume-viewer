CC ?= cc
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -Wall -Wextra -Wno-unused-parameter -Isrc

GTK_CFLAGS := $(shell pkg-config --cflags gtk+-3.0)
GTK_LIBS := $(shell pkg-config --libs gtk+-3.0)
GLIB_CFLAGS := $(shell pkg-config --cflags glib-2.0)
GLIB_LIBS := $(shell pkg-config --libs glib-2.0)

VIEWER := build/volume-viewer

.PHONY: all run test clean

all: $(VIEWER)

$(VIEWER): src/main.c src/volume.c src/volume.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GTK_CFLAGS) -o $@ src/main.c src/volume.c $(GTK_LIBS)

build/test_volume: tests/test_volume.c src/volume.c src/volume.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) -o $@ tests/test_volume.c src/volume.c $(GLIB_LIBS)

run: $(VIEWER)
	$(VIEWER)

test: $(VIEWER) build/test_volume
	build/test_volume
	tests/window_test.sh $(VIEWER)

clean:
	rm -rf build
