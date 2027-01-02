// Adaptado do Hidden Bar (HBNativeVisibilityShim), © 2026 Console Labs, licença MIT (ver NOTICE).
#import "NotchLumeMenuBarShim.h"
#import <dlfcn.h>
#import <objc/message.h>

static SEL initSelector(void) { return NSSelectorFromString(@"initWithAllowedSystemItems:allowedBundleIdentifiers:"); }
static SEL activateSelector(void) { return NSSelectorFromString(@"activateWithConfiguration:completionHandler:"); }
static SEL invalidateSelector(void) { return NSSelectorFromString(@"invalidate"); }

static NSError *failure(NSString *reason) {
    return [NSError errorWithDomain:@"NotchLumeMenuBar" code:1 userInfo:@{NSLocalizedDescriptionKey: reason}];
}

BOOL NLMenuBarIsAvailable(void) {
    if (!dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW | RTLD_LOCAL)) return NO;
    Class configuration = NSClassFromString(@"MBAssessmentModeConfiguration");
    Class assertion = NSClassFromString(@"MBAssessmentModeAssertion");
    return configuration && assertion && [configuration instancesRespondToSelector:initSelector()]
        && [assertion instancesRespondToSelector:activateSelector()] && [assertion instancesRespondToSelector:invalidateSelector()];
}

void NLMenuBarActivate(NSArray<NSNumber *> *systemItems, NSArray<NSString *> *bundleIdentifiers,
                       void (^completion)(id _Nullable, NSError *_Nullable)) {
    void (^finish)(id, NSError *) = ^(id assertion, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(assertion, error); });
    };
    if (!NLMenuBarIsAvailable()) return finish(nil, failure(@"MenuBarClientCore não existe neste macOS"));
    @try {
        id configuration = ((id (*)(id, SEL, NSArray *, NSArray *))objc_msgSend)(
            [NSClassFromString(@"MBAssessmentModeConfiguration") alloc], initSelector(), [systemItems copy], [bundleIdentifiers copy]);
        id assertion = [[NSClassFromString(@"MBAssessmentModeAssertion") alloc] init];
        if (!configuration || !assertion) return finish(nil, failure(@"Não foi possível criar a restrição"));
        ((void (*)(id, SEL, id, void (^)(NSError *)))objc_msgSend)(assertion, activateSelector(), configuration, ^(NSError *error) {
            finish(error ? nil : assertion, error);
        });
    } @catch (NSException *e) {
        finish(nil, failure([NSString stringWithFormat:@"%@: %@", e.name, e.reason]));
    }
}

void NLMenuBarInvalidate(id assertion) {
    @try {
        if ([assertion respondsToSelector:invalidateSelector()]) ((void (*)(id, SEL))objc_msgSend)(assertion, invalidateSelector());
    } @catch (NSException *e) {
        NSLog(@"NotchLume: a barra de menus não largou a restrição (%@)", e.reason);
    }
}
