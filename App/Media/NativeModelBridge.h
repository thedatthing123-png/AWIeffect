#import <Foundation/Foundation.h>
#import <SceneKit/SceneKit.h>
#import <Metal/MTLDrawable.h>

NS_ASSUME_NONNULL_BEGIN
#if !TARGET_OS_SIMULATOR
// The simulator drawable does not expose the display presentation callback.
// Keep the public Metal selector and its block signature in the device SDK.
static inline void AWIObservePresentation(id<MTLDrawable> drawable, void (^record)(double)) {
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        if (shown.presentedTime > 0) record(shown.presentedTime);
    }];
}
#endif

@interface AWIModelLoader : NSObject
+ (nullable SCNScene *)sceneAtURL:(NSURL *)url error:(NSError **)error NS_SWIFT_NAME(load(url:));
@end
NS_ASSUME_NONNULL_END
