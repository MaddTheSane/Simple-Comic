//
//  TSSTCb7FixtureTests.m
//  Runs the cb7zoo fixtures through the app's archive reader and the Quick Look
//  page selection.
//

#import <XCTest/XCTest.h>
#import <XADMaster/XADArchive.h>
#import "TSSTPreviewPageSelection.h"
#import "SimpleComicAppDelegate.h"
#import "TSSTSessionWindowController.h"
#import "TSSTManagedSession.h"
#import "TSSTPage.h"
#import "TSSTPage+CoreDataProperties.h"
#import "TSSTPageDecodeCache.h"
#import "TSSTXADArchiveSource.h"
#import "TSSTArchiveByteSource.h"

@interface TSSTSessionWindowController (PageReadinessTesting)
- (BOOL)pageIsSafeToInspectSynchronously:(nullable TSSTPage *)page;
- (BOOL)pageIsReadyToDisplaySynchronously:(nullable TSSTPage *)page;
- (void)prepareEdgeBlurSourceForPage:(TSSTPage *)page completion:(nullable void (^)(void))completion;
@end

@interface TSSTCb7FixtureTests : XCTestCase
@end

@implementation TSSTCb7FixtureTests

- (NSURL *)fixture:(NSString *)name {
	NSURL *url = [[NSBundle bundleForClass:self.class] URLForResource:name.stringByDeletingPathExtension
														withExtension:name.pathExtension
														 subdirectory:@"cb7zoo"];
	XCTAssertNotNil(url, @"%@ is not in the test bundle", name);
	return url;
}

// Entry indexes of the images the preview would list, or nil if the archive won't open.
- (nullable NSArray<NSNumber *> *)imageEntriesIn:(XADArchive *)archive {
	if (!archive) return nil;
	NSMutableArray *entries = [NSMutableArray array];
	for (NSInteger i = 0; i < archive.numberOfEntries; i++) {
		if ([[archive nameOfEntry:i].pathExtension.lowercaseString isEqual:@"jpg"]) [entries addObject:@(i)];
	}
	return entries;
}

// Valid archives list the expected pages and every page the preview selects can be read,
// including the 25-page boundary of jj-30pages (26 selected: 25 plus the last).
- (void)testPreviewSelectionReadsRealPages {
	NSDictionary *expected = @{@"jj-4pages.cb7": @4, @"jj-solid.cb7": @4, @"jj-30pages.cb7": @30};
	for (NSString *name in expected) {
		XADArchive *archive = [[XADArchive alloc] initWithFileURL:[self fixture:name] delegate:nil error:NULL];
		NSArray *entries = [self imageEntriesIn:archive];
		XCTAssertEqual(entries.count, [expected[name] unsignedIntegerValue], @"%@", name);
		NSArray<NSNumber *> *offsets = TSSTPreviewPageOffsets(entries.count, 25);
		XCTAssertEqual(offsets.count, MIN(entries.count, 26u), @"%@", name);
		for (NSNumber *offset in offsets) {
			NSData *data = [archive contentsOfEntry:[entries[offset.integerValue] integerValue]];
			XCTAssertGreaterThan(data.length, 0u, @"%@ page %@", name, offset);
		}
	}
}

// A broken or empty archive gives a short or empty page list, never an offset past the end.
- (void)testTruncatedAndEmptyArchivesStaySafe {
	for (NSString *name in @[@"jj-truncated.cb7", @"jj-empty.cb7"]) {
		XADArchive *archive = [[XADArchive alloc] initWithFileURL:[self fixture:name] delegate:nil error:NULL];
		NSArray *entries = [self imageEntriesIn:archive] ?: @[];
		for (NSNumber *offset in TSSTPreviewPageOffsets(entries.count, 25)) {
			XCTAssertLessThan(offset.unsignedIntegerValue, entries.count, @"%@", name);
		}
		if ([name isEqual:@"jj-empty.cb7"]) XCTAssertEqual(entries.count, 0u);
	}
}

// Reading a 7z page means decompressing it (a whole solid block, at worst),
// so the window must not do that on the main thread when turning pages.
- (void)testSevenZipPagesAreNotReadOnTheMainThread {
	SimpleComicAppDelegate *delegate = (SimpleComicAppDelegate *)NSApp.delegate;
	TSSTManagedSession *session = [delegate newSessionWithFileURLs:@[[self fixture:@"jj-4pages.cb7"]]];
	TSSTSessionWindowController *controller = [[TSSTSessionWindowController alloc] initWithSession:session];
	(void)controller.window;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
	while ((session.loading || session.images.count == 0) && deadline.timeIntervalSinceNow > 0) {
		[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	NSArray<TSSTPage *> *pages = controller.pageController.arrangedObjects;
	XCTAssertEqual(pages.count, 4u);
	TSSTPage *page = pages.lastObject;

	// Let any pre-decode finish before emptying the cache.
	dispatch_sync(TSSTPageDecodeCache.sharedCache.decodeQueue, ^{});
	[TSSTPageDecodeCache.sharedCache removeAllObjects];

	page.aspectRatio = 0;
	XCTAssertFalse([controller pageIsSafeToInspectSynchronously:page]);
	// A known shape doesn't make the bytes any cheaper to get.
	page.aspectRatio = 0.7;
	XCTAssertFalse([controller pageIsReadyToDisplaySynchronously:page]);

	// Once decoded in the background it shows at once, shape included.
	page.aspectRatio = 0;
	XCTestExpectation *decoded = [self expectationWithDescription:@"decoded"];
	[TSSTPageDecodeCache.sharedCache decodePages:@[page] whileCurrent:^BOOL{ return YES; } completion:^(BOOL ran) { [decoded fulfill]; }];
	[self waitForExpectations:@[decoded] timeout:30];
	XCTAssertTrue([controller pageIsReadyToDisplaySynchronously:page]);
	XCTAssertGreaterThan(page.aspectRatio, 0);

	[controller.window orderOut:nil];
	[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	[delegate.managedObjectContext deleteObject:session];
}

// A solid archive is decompressed once; after that any page, in any order,
// comes from the unpacked copy.
- (void)testSolidArchiveIsUnpackedOnce {
	NSURL *url = [self fixture:@"jj-solid.cb7"];
	TSSTXADArchiveSource *source = [[TSSTXADArchiveSource alloc] initWithByteSource:[TSSTFileByteSource sourceWithFileURL:url error:NULL]
																			   name:url.lastPathComponent path:url.path
																		   password:nil passwordProvider:nil error:NULL];
	XCTAssertTrue([source parseWithEntryBatchHandler:^(NSArray<TSSTXADArchiveEntry *> *batch, BOOL isFinal, NSError *error) {}]);
	XCTAssertTrue(source.unpacksSolidEntries);

	XADArchive *archive = [[XADArchive alloc] initWithFileURL:url delegate:nil error:NULL];
	// Last page first: it has to wait for the pass, the others are behind it.
	for (NSNumber *entry in [self imageEntriesIn:archive].reverseObjectEnumerator) {
		XCTAssertEqualObjects([source dataForEntry:entry.unsignedIntegerValue error:NULL], [archive contentsOfEntry:entry.integerValue]);
		XCTAssertTrue([source isEntryUnpacked:entry.unsignedIntegerValue]);
	}
}

- (TSSTXADArchiveSource *)parsedSource:(NSString *)name password:(nullable NSString *)password {
	NSURL *url = [self fixture:name];
	TSSTXADArchiveSource *source = [[TSSTXADArchiveSource alloc] initWithByteSource:[TSSTFileByteSource sourceWithFileURL:url error:NULL]
																			   name:url.lastPathComponent path:url.path
																		   password:password passwordProvider:nil error:NULL];
	XCTAssertTrue([source parseWithEntryBatchHandler:^(NSArray<TSSTXADArchiveEntry *> *batch, BOOL isFinal, NSError *error) {}], @"%@", name);
	return source;
}

// A solid archive with more than one block unpacks across the boundary.
- (void)testSolidArchiveWithSeveralBlocksIsUnpacked {
	TSSTXADArchiveSource *source = [self parsedSource:@"jj-2blocks.cb7" password:nil];
	XCTAssertTrue(source.unpacksSolidEntries);
	XADArchive *archive = [[XADArchive alloc] initWithFileURL:[self fixture:@"jj-2blocks.cb7"] delegate:nil error:NULL];
	NSArray<NSNumber *> *entries = [self imageEntriesIn:archive];
	XCTAssertEqual(entries.count, 4u);
	for (NSNumber *entry in entries.reverseObjectEnumerator) {
		XCTAssertEqualObjects([source dataForEntry:entry.unsignedIntegerValue error:NULL], [archive contentsOfEntry:entry.integerValue]);
		XCTAssertTrue([source isEntryUnpacked:entry.unsignedIntegerValue]);
	}
}

// Decrypted pages are never written to disk.
- (void)testEncryptedSolidArchiveIsNotUnpacked {
	XCTAssertFalse([self parsedSource:@"jj-encrypted.cb7" password:@"jessie"].unpacksSolidEntries);
}

// Comics named .cbz that are really 7-Zip open like any other, solid or not.
- (void)testSevenZipNamedAsZipOpens {
	SimpleComicAppDelegate *delegate = (SimpleComicAppDelegate *)NSApp.delegate;
	for (NSString *name in @[@"jj-solid-7z.cbz", @"jj-4pages-7z.cbz"]) {
		TSSTManagedSession *session = [delegate newSessionWithFileURLs:@[[self fixture:name]]];
		TSSTSessionWindowController *controller = [self openController:session];
		NSArray<TSSTPage *> *pages = controller.pageController.arrangedObjects;
		XCTAssertEqual(pages.count, 4u, @"%@", name);
		TSSTXADArchiveSource *source = [(id)pages.lastObject.group valueForKey:@"builtXADSource"];
		XCTAssertNotNil(source, @"%@", name);
		XCTAssertEqual(source.unpacksSolidEntries, [name isEqual:@"jj-solid-7z.cbz"], @"%@", name);
		XADArchive *archive = [[XADArchive alloc] initWithFileURL:[self fixture:name] delegate:nil error:NULL];
		for (TSSTPage *page in pages.reverseObjectEnumerator) {
			XCTAssertEqualObjects(page.pageData, [archive contentsOfEntry:page.index.integerValue], @"%@", name);
		}
		[self closeController:controller];
	}
}

// The blurred-edge source is rendered off the main thread, so the managed
// page may only be written once back on it.
- (void)testBlurSourceStoresTheThumbnailOnTheMainThread {
	SimpleComicAppDelegate *delegate = (SimpleComicAppDelegate *)NSApp.delegate;
	[self useBackgroundMode:TSSTBackgroundModeSolid]; // no prefetch of its own
	TSSTManagedSession *session = [delegate newSessionWithFileURLs:@[[self fixture:@"jj-4pages-7z.cbz"]]];
	TSSTSessionWindowController *controller = [self openController:session];
	TSSTPage *page = [controller.pageController.arrangedObjects lastObject];
	page.thumbnailData = nil;
	XCTAssertNotNil(page.pageData); // local now, so the prefetch takes it

	XCTestExpectation *prepared = [self expectationWithDescription:@"prepared"];
	[controller prepareEdgeBlurSourceForPage:page completion:^{ [prepared fulfill]; }];
	[NSThread sleepForTimeInterval:1]; // the main queue can't run meanwhile
	XCTAssertNil(page.thumbnailData);
	[self waitForExpectations:@[prepared] timeout:30];
	XCTAssertNotNil(page.thumbnailData);
	[self closeController:controller];
}

- (TSSTSessionWindowController *)openController:(TSSTManagedSession *)session {
	TSSTSessionWindowController *controller = [[TSSTSessionWindowController alloc] initWithSession:session];
	(void)controller.window;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
	while ((session.loading || session.images.count == 0) && deadline.timeIntervalSinceNow > 0) {
		[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	return controller;
}

// What the close button and Cmd-W do; -close alone keeps the session.
- (void)closeController:(TSSTSessionWindowController *)controller {
	[(id<NSWindowDelegate>)controller windowShouldClose:controller.window];
	[controller.window orderOut:nil];
	[(SimpleComicAppDelegate *)NSApp.delegate saveContext];
	[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
}

- (void)testNonSolidArchiveIsNotUnpacked {
	NSURL *url = [self fixture:@"jj-4pages.cb7"];
	TSSTXADArchiveSource *source = [[TSSTXADArchiveSource alloc] initWithByteSource:[TSSTFileByteSource sourceWithFileURL:url error:NULL]
																			   name:url.lastPathComponent path:url.path
																		   password:nil passwordProvider:nil error:NULL];
	XCTAssertTrue([source parseWithEntryBatchHandler:^(NSArray<TSSTXADArchiveEntry *> *batch, BOOL isFinal, NSError *error) {}]);
	XCTAssertFalse(source.unpacksSolidEntries);
}

- (void)testUnpackingLeavesDiskSpaceFree {
	const unsigned long long gb = 1ULL << 30;
	XCTAssertTrue([TSSTXADArchiveSource canUnpackBytes:gb availableCapacity:10 * gb]);
	XCTAssertFalse([TSSTXADArchiveSource canUnpackBytes:9 * gb availableCapacity:10 * gb]);
	XCTAssertFalse([TSSTXADArchiveSource canUnpackBytes:1 availableCapacity:gb]);
	XCTAssertFalse([TSSTXADArchiveSource canUnpackBytes:1 availableCapacity:0]);
}

// Restored after the test: these are the app's real defaults.
- (void)useBackgroundMode:(NSInteger)mode {
	NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
	id previous = [defaults objectForKey:TSSTBackgroundMode];
	[defaults setInteger:mode forKey:TSSTBackgroundMode];
	[self addTeardownBlock:^{ [defaults setObject:previous forKey:TSSTBackgroundMode]; }];
}

- (void)testClosingAComicFreesTheUnpackedCopy {
	[self useBackgroundMode:TSSTBackgroundModeBlurredEdges]; // prefetches while closing
	SimpleComicAppDelegate *delegate = (SimpleComicAppDelegate *)NSApp.delegate;
	TSSTManagedSession *session = [delegate newSessionWithFileURLs:@[[self fixture:@"jj-solid.cb7"]]];
	TSSTSessionWindowController *controller = [[TSSTSessionWindowController alloc] initWithSession:session];
	(void)controller.window;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
	while ((session.loading || session.images.count == 0) && deadline.timeIntervalSinceNow > 0) {
		[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	TSSTPage *page = [controller.pageController.arrangedObjects lastObject];
	TSSTXADArchiveSource *source = [(id)page.group valueForKey:@"builtXADSource"];
	XCTAssertNotNil([source dataForEntry:page.index.unsignedIntegerValue error:NULL]);
	XCTAssertGreaterThan(source.unpackedFileSize, 0u);

	// What the close button and Cmd-W do; -close alone keeps the session.
	[(id<NSWindowDelegate>)controller windowShouldClose:controller.window];
	[controller.window orderOut:nil];
	[delegate saveContext];
	[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	XCTAssertEqual(source.unpackedFileSize, 0u);
}

@end
