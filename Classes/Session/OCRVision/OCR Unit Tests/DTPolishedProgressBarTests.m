//
//  DTPolishedProgressBarTests.m
//  OCR Unit Tests
//
//  The timeline bar splits into read and unread at a high-contrast marker,
//  with a faint hint of cached pages while streaming. Renders the real view
//  and samples pixels.
//

#import <XCTest/XCTest.h>

@interface DTPolishedProgressBarTests : XCTestCase
@end

@implementation DTPolishedProgressBarTests

static const CGFloat kWidth = 200;

/// Renders the bar (10 pages, 200 pt wide) and returns the colour of the
/// bar row at the centre of `page`.
- (NSColor *)barColorAtPage:(NSInteger)page
                    current:(NSInteger)current
                     loaded:(nullable NSIndexSet *)loaded
                 leftToRight:(BOOL)ltr
{
	CGFloat x = ltr ? (page + 0.5) * kWidth / 10 : kWidth - (page + 0.5) * kWidth / 10;
	return [self colorAtX:x current:current loaded:loaded leftToRight:ltr appearance:NSAppearanceNameAqua];
}

- (NSColor *)colorAtX:(CGFloat)x
              current:(NSInteger)current
               loaded:(nullable NSIndexSet *)loaded
          leftToRight:(BOOL)ltr
           appearance:(NSAppearanceName)name
{
	// The Swift class isn't visible through a header in this target, so it
	// is looked up by its module-qualified name and driven through KVC.
	Class cls = NSClassFromString(@"Simple_Comic.DTPolishedProgressBar");
	XCTAssertNotNil(cls);
	NSView *bar = [[cls alloc] initWithFrame:NSMakeRect(0, 0, kWidth, 20)];
	[bar setValue:@10 forKey:@"maxValue"];
	[bar setValue:@(current) forKey:@"currentValue"];
	[bar setValue:@(ltr) forKey:@"leftToRight"];
	// nil `loaded`: nothing streams, so every page counts as loaded.
	[bar setValue:loaded forKey:@"bufferedIndexes"];
	NSBitmapImageRep *rep = [bar bitmapImageRepForCachingDisplayInRect:bar.bounds];
	__block NSColor *result = nil;
	NSAppearance *appearance = [NSAppearance appearanceNamed:name];
	bar.appearance = appearance;
	[appearance performAsCurrentDrawingAppearance:^{
		[bar cacheDisplayInRect:bar.bounds toBitmapImageRep:rep];
		// Two points down from the top is inside the 5 pt bar.
		CGFloat scale = (CGFloat)rep.pixelsWide / kWidth; // the bitmap is backing-scale sized
		result = [[rep colorAtX:(NSInteger)(x * scale) y:(NSInteger)(2 * scale)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
	}];
	return result;
}

- (BOOL)color:(NSColor *)a isCloseTo:(NSColor *)b
{
	return fabs(a.redComponent - b.redComponent) < 0.02 && fabs(a.greenComponent - b.greenComponent) < 0.02 && fabs(a.blueComponent - b.blueComponent) < 0.02 && fabs(a.alphaComponent - b.alphaComponent) < 0.02;
}

- (void)testLoadedAndUnloadedPagesDrawDifferently
{
	NSIndexSet *loaded = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(5, 5)];
	NSColor *unloaded = [self barColorAtPage:3 current:0 loaded:loaded leftToRight:YES];
	NSColor *loadedColor = [self barColorAtPage:6 current:0 loaded:loaded leftToRight:YES];
	XCTAssertFalse([self color:unloaded isCloseTo:loadedColor], @"cached and uncached unread pages must differ");
}

- (void)testReadAndUnreadDrawDifferently
{
	for (NSAppearanceName name in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
		NSColor *read = [self colorAtX:30 current:4 loaded:nil leftToRight:YES appearance:name];
		NSColor *unread = [self colorAtX:170 current:4 loaded:nil leftToRight:YES appearance:name];
		XCTAssertFalse([self color:read isCloseTo:unread], @"%@", name);
	}
}

- (void)testLightAccentStillStandsApartFromTheTrack
{
	Class cls = NSClassFromString(@"Simple_Comic.DTPolishedProgressBar");
	SEL selector = NSSelectorFromString(@"readColorForAccent:");
	NSColor *(*readColor)(Class, SEL, NSColor *) = (void *)[cls methodForSelector:selector];
	[[NSAppearance appearanceNamed:NSAppearanceNameAqua] performAsCurrentDrawingAppearance:^{
		NSColor *read = [readColor(cls, selector, NSColor.systemYellowColor) colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
		// The Light track is a grey of about 0.8; yellow on its own is as bright.
		CGFloat brightness = 0.21 * read.redComponent + 0.72 * read.greenComponent + 0.07 * read.blueComponent;
		XCTAssertLessThan(brightness, 0.6);
	}];
}

- (void)testMarkerStandsOutFromBothSides
{
	// current 4 of 10: the read part ends at x=100, the marker covers 97-100.
	for (NSAppearanceName name in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
		NSColor *marker = [self colorAtX:98.5 current:4 loaded:nil leftToRight:YES appearance:name];
		NSColor *read = [self colorAtX:30 current:4 loaded:nil leftToRight:YES appearance:name];
		NSColor *unread = [self colorAtX:170 current:4 loaded:nil leftToRight:YES appearance:name];
		XCTAssertFalse([self color:marker isCloseTo:read], @"%@", name);
		XCTAssertFalse([self color:marker isCloseTo:unread], @"%@", name);
	}
}

- (void)testNoCacheHintWhenNothingStreamsOrAllIsCached
{
	NSIndexSet *all = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 10)];
	NSColor *local = [self barColorAtPage:8 current:2 loaded:nil leftToRight:YES];
	NSColor *complete = [self barColorAtPage:8 current:2 loaded:all leftToRight:YES];
	NSColor *uncached = [self barColorAtPage:8 current:2 loaded:[NSIndexSet indexSet] leftToRight:YES];
	XCTAssertTrue([self color:local isCloseTo:complete]);
	XCTAssertTrue([self color:local isCloseTo:uncached], @"the plain track means no hint");
}

- (void)testRightToLeftMirrorsReadAndCachedRuns
{
	NSIndexSet *loaded = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(5, 5)];
	NSColor *read = [self barColorAtPage:0 current:1 loaded:loaded leftToRight:NO];
	NSColor *uncached = [self barColorAtPage:3 current:1 loaded:loaded leftToRight:NO];
	NSColor *cached = [self barColorAtPage:6 current:1 loaded:loaded leftToRight:NO];
	NSColor *ltrRead = [self barColorAtPage:0 current:1 loaded:loaded leftToRight:YES];
	XCTAssertTrue([self color:read isCloseTo:ltrRead]);
	XCTAssertFalse([self color:read isCloseTo:uncached]);
	XCTAssertFalse([self color:uncached isCloseTo:cached]);
}

@end
