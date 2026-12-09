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

$(VIEWER): src/main.c src/volume.c src/volume.h src/scroll.c src/scroll.h src/solid.c src/solid.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GTK_CFLAGS) -o $@ src/main.c src/volume.c src/scroll.c src/solid.c $(GTK_LIBS) -lm

build/test_volume: tests/test_volume.c src/volume.c src/volume.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) -o $@ tests/test_volume.c src/volume.c $(GLIB_LIBS) -lm

build/test_scroll: tests/test_scroll.c src/scroll.c src/scroll.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) -o $@ tests/test_scroll.c src/scroll.c $(GLIB_LIBS)

build/test_solid: tests/test_solid.c src/solid.c src/solid.h src/volume.c src/volume.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) -o $@ tests/test_solid.c src/solid.c src/volume.c $(GLIB_LIBS) -lm

build/scroll_inject.so: tests/scroll_inject.c
	@mkdir -p build
	$(CC) $(CFLAGS) $(GTK_CFLAGS) -shared -fPIC -o $@ tests/scroll_inject.c $(GTK_LIBS)

build/screenshot: tests/screenshot.c
	@mkdir -p build
	$(CC) $(CFLAGS) $(GTK_CFLAGS) -o $@ tests/screenshot.c $(GTK_LIBS)

build/drag_source: tests/drag_source.c
	@mkdir -p build
	$(CC) $(CFLAGS) $(GTK_CFLAGS) -o $@ tests/drag_source.c $(GTK_LIBS)

run: $(VIEWER)
	$(VIEWER)

test: $(VIEWER) build/test_volume build/test_scroll build/test_solid build/scroll_inject.so build/screenshot \
		build/drag_source
	build/test_volume
	build/test_scroll
	build/test_solid
	tests/window_test.sh $(VIEWER) build/scroll_inject.so build/screenshot build/drag_source

clean:
	rm -rf build
