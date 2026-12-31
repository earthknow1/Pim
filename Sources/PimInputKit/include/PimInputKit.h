#import <InputMethodKit/InputMethodKit.h>

NS_SWIFT_UI_ACTOR
@interface PimInputHost : IMKInputController
@end

// IMK dispatches to the server's run loop. Swift needs the isolation on each
// inherited method, even when the controller itself is on the main actor.
@interface PimInputHost (IMKCallbacks)
- (void)activateServer:(id)sender NS_SWIFT_UI_ACTOR;
- (void)deactivateServer:(id)sender NS_SWIFT_UI_ACTOR;
- (void)commitComposition:(id)sender NS_SWIFT_UI_ACTOR;
- (void)hidePalettes NS_SWIFT_UI_ACTOR;
- (BOOL)handleEvent:(NSEvent *)event client:(id)sender NS_SWIFT_UI_ACTOR;
- (NSMenu *)menu NS_SWIFT_UI_ACTOR;
@end
