//
//  TSSTArchiveScanEndToEndTests.m
//  Drives the real -[SimpleComicAppDelegate addFileURLs:toSession:] path (the
//  one File > Open uses) with bundled cb7zoo fixtures: the session must report
//  "loading" from the moment the scan is queued until its pages land.
//
//  No windows are created and nothing here can raise an alert: only a session
//  and its archive groups are inserted into the app's (test-redirected) store,
//  and they are deleted again in -tearDown.
//

#import <XCTest/XCTest.h>
#import "TSSTSessionWindowController.h"
#import "TSSTPage.h"
#import "TSSTPage+CoreDataProperties.h"
#import "SimpleComicAppDelegate.h"
#import "TSSTManagedSession.h"

@interface TSSTSessionWindowController (FindTesting)
- (void)observationsForFindIndex:(NSInteger)index completion:(void (^)(NSArray *pieces))completion;
- (void)cancelObservations;
@end

@interface TSSTArchiveScanEndToEndTests : XCTestCase
@property (nonatomic, strong) SimpleComicAppDelegate *delegate;
@property (nonatomic, strong) TSSTManagedSession *session;
@end

@implementation TSSTArchiveScanEndToEndTests

- (void)setUp
{
	[super setUp];
	self.delegate = (SimpleComicAppDelegate *)NSApp.delegate;
	XCTAssertTrue([self.delegate isKindOfClass: SimpleComicAppDelegate.class], @"tests must run hosted in Simple Comic");
	self.session = [NSEntityDescription insertNewObjectForEntityForName: @"Session" inManagedObjectContext: self.delegate.managedObjectContext];
}

- (void)tearDown
{
	// Any scan still in flight sees the deleted session and discards its result.
	[self.delegate.managedObjectContext deleteObject: self.session];
	self.session = nil;
	[super tearDown];
}

- (NSURL *)fixture:(NSString *)name
{
	NSURL *url = [[NSBundle bundleForClass: self.class] URLForResource: name.stringByDeletingPathExtension
														 withExtension: name.pathExtension
														  subdirectory: @"cb7zoo"];
	XCTAssertNotNil(url, @"%@ is not in the test bundle", name);
	return url;
}

/// Fails unless the session stops loading, with nothing left pending, within the timeout.
- (void)waitForLoadingToEnd
{
	XCTKVOExpectation *done = [[XCTKVOExpectation alloc] initWithKeyPath: @"loading" object: self.session expectedValue: @NO];
	[self waitForExpectations: @[done] timeout: 30];
	XCTAssertFalse(self.session.loading);
	XCTAssertEqual(self.session.pendingScanCount, 0u);
}

// Find reads and recognizes a page off the main thread, and always reports
// back on main, cancelled or not.
- (void)testFindRecognitionIsQueuedAndReportsOnMain
{
	[self.delegate addFileURLs: @[[self fixture: @"jj-4pages.cb7"]] toSession: self.session];
	[self waitForLoadingToEnd];
	TSSTSessionWindowController *controller = [[TSSTSessionWindowController alloc] initWithSession: self.session];
	(void)controller.window;
	for (NSNumber *cancel in @[@NO, @YES])
	{
		XCTestExpectation *done = [self expectationWithDescription: @"find"];
		__block BOOL reported = NO;
		TSSTPage *page = [controller.pageController.arrangedObjects firstObject]; // the one with text
		page.width = 0; // reading the page here would set it
		[controller observationsForFindIndex: 0 completion: ^(NSArray *pieces) {
			XCTAssertTrue(NSThread.isMainThread);
			if (!cancel.boolValue) { XCTAssertGreaterThan(pieces.count, 0u); }
			reported = YES;
			[done fulfill];
		}];
		XCTAssertFalse(reported);
		XCTAssertEqual(page.width, 0);
		if (cancel.boolValue) { [controller cancelObservations]; }
		[self waitForExpectations: @[done] timeout: 60];
	}
	[controller.window orderOut: nil];
}

// Loading is YES as soon as the add returns (the scan runs off the main
// thread), then the pages arrive and loading ends with the count balanced.
- (void)testArchiveScanKeepsSessionLoadingUntilPagesArrive
{
	[self.delegate addFileURLs: @[[self fixture: @"jj-4pages.cb7"]] toSession: self.session];
	XCTAssertTrue(self.session.loading, @"loading must be set before addFileURLs:toSession: returns");
	XCTAssertEqual(self.session.pendingScanCount, 1u);
	XCTAssertEqual(self.session.images.count, 0u, @"pages must not appear before the scan lands");

	[self waitForLoadingToEnd];
	XCTAssertEqual(self.session.images.count, 4u);
}

// A truncated or empty archive must still end the loading state (no hang, no
// leaked pending count), whatever pages it manages to yield.
- (void)testBrokenArchivesStillEndLoading
{
	for (NSString *name in @[@"jj-truncated.cb7", @"jj-empty.cb7"]) {
		[self.delegate addFileURLs: @[[self fixture: name]] toSession: self.session];
		XCTAssertTrue(self.session.loading, @"%@", name);
		[self waitForLoadingToEnd];
	}
}

// Two archives added back to back: loading must not end until both have
// landed, so the window never reports "done" with only the first one's pages.
- (void)testBackToBackArchivesStayLoadingUntilBothLand
{
	[self.delegate addFileURLs: @[[self fixture: @"jj-4pages.cb7"]] toSession: self.session];
	[self.delegate addFileURLs: @[[self fixture: @"jj-solid.cb7"]] toSession: self.session];
	XCTAssertTrue(self.session.loading);
	XCTAssertEqual(self.session.pendingScanCount, 2u);

	[self waitForLoadingToEnd];
	XCTAssertEqual(self.session.images.count, 8u, @"both archives' pages must be present when loading ends");
}

@end
