// Entry point for the LCEdgeDock dylib.
//
// LiveContainer loads global tweaks into every guest app, and — with
// the developer-mode "inject into LiveContainer itself"
// (LCLoadTweaksToSelf) toggle on — into the LiveContainer host
// process. This constructor runs in all three contexts (host,
// classic guest, multitask LiveProcess guest); the Swift side
// detects which role this process has and mounts the edge handle
// accordingly. Keep this constructor trivial: no file IO, no
// swizzling, nothing that can crash a guest app at load time.

#import <Foundation/Foundation.h>

extern void LCEdgeDockStart(void);

__attribute__((constructor))
static void LCEdgeDockConstructor(void) {
    LCEdgeDockStart();
}
