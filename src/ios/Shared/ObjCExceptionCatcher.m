#import "ObjCExceptionCatcher.h"

BOOL PsycheCatchObjCException(void (NS_NOESCAPE ^block)(void), NSString *_Nullable *_Nullable reason) {
    @try {
        block();
        return YES;
    } @catch (NSException *ex) {
        if (reason) {
            *reason = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason ?: @"(no reason)"];
        }
        return NO;
    }
}

CKContainer *PsycheOpenCloudContainer(NSString *identifier, NSString **reason) {
    __block CKContainer *container = nil;
    BOOL opened = PsycheCatchObjCException(^{
        container = [CKContainer containerWithIdentifier:identifier];
    }, reason);
    return opened ? container : nil;
}
