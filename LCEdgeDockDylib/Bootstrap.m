// Entry point for the LCEdgeDock dylib.
//
// LiveContainer loads global tweaks into every guest app, and — with
// the developer-mode "inject into LiveContainer itself"
// (LCLoadTweaksToSelf) toggle on — into the LiveContainer host
// process. Only the host instance does anything (auto-collapse the
// official multitask dock); guest instances return immediately.
// Keep this constructor trivial: no file IO, nothing that can crash
// a guest app at load time.

#import <Foundation/Foundation.h>

extern void LCEdgeDockStart(void);

__attribute__((constructor))
static void LCEdgeDockConstructor(void) {
    LCEdgeDockStart();
}
