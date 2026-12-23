#import <Foundation/Foundation.h>

// Pochette du morceau en cours, écrite dans le fichier ISLAND_ART.
// Chargé par /usr/bin/perl, car macOS ne la donne qu'à ses propres outils.
@interface NSObject (MediaRemote)
+ (id)localNowPlayingPlayerPath;
- (id)initWithPlayerPath:(id)path;
- (void)requestNowPlayingItemArtworkWithCompletion:(void (^)(id, NSError *))done;
- (NSData *)imageData;
@end

__attribute__((visibility("default"))) void island_artwork(void) {
    @autoreleasepool {
        const char *path = getenv("ISLAND_ART");
        if (!path) return;
        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/MediaRemote.framework"] load];
        Class R = NSClassFromString(@"MRNowPlayingRequest");
        if (![R instancesRespondToSelector:@selector(requestNowPlayingItemArtworkWithCompletion:)]) return;
        dispatch_semaphore_t wait = dispatch_semaphore_create(0);
        NSString *file = @(path);
        [[[R alloc] initWithPlayerPath:[R localNowPlayingPlayerPath]] requestNowPlayingItemArtworkWithCompletion:^(id art, NSError *e) {
            if ([art respondsToSelector:@selector(imageData)]) [[art imageData] writeToFile:file atomically:YES];
            dispatch_semaphore_signal(wait);
        }];
        dispatch_semaphore_wait(wait, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC));
    }
}
