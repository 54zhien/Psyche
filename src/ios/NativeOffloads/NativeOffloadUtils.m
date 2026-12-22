//
//  NativeOffloadUtils.m
//  PsycheApp
//
//  Shared utilities for native offload CLI tools.
//

#import "NativeOffloadUtils.h"
#import "Psyche-Swift.h"   // OffloadDispatchGate (T-offload-dispatch-gate)
#include "kernel/native_offload.h"
#include "kernel/fs.h"
#include "kernel/task.h"
#include "fs/fd.h"
#include "fs/path.h"
#include <unistd.h>
#include <sys/select.h>
#include <string.h>

// ── Error code constants ──
NSString *const NOFF_ERR_AUTHORIZATION_DENIED       = @"authorization_denied";
NSString *const NOFF_ERR_AUTHORIZATION_NOT_DETERMINED = @"authorization_not_determined";
NSString *const NOFF_ERR_NOT_AVAILABLE              = @"not_available";
NSString *const NOFF_ERR_INVALID_ARGS               = @"invalid_args";
NSString *const NOFF_ERR_NO_DATA                    = @"no_data";
NSString *const NOFF_ERR_INTERNAL_ERROR             = @"internal_error";

// ── Argument helpers ──

NSString *_Nullable noff_find_arg(int argc, char **argv, const char *name) {
    for (int i = 1; i < argc - 1; i++) {
        if (strcmp(argv[i], name) == 0) {
            return [NSString stringWithUTF8String:argv[i + 1]];
        }
    }
    return nil;
}

BOOL noff_has_flag(int argc, char **argv, const char *name) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], name) == 0) return YES;
    }
    return NO;
}

NSString *_Nullable noff_get_subcommand(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (argv[i][0] != '-') {
            return [NSString stringWithUTF8String:argv[i]];
        }
        // Skip argument value for known option patterns (--key value)
        if (argv[i][0] == '-' && argv[i][1] == '-' && i + 1 < argc && argv[i + 1][0] != '-') {
            i++; // skip value
        }
    }
    return nil;
}

NSArray<NSString *> *noff_positional_args(int argc, char **argv) {
    NSMutableArray *args = [NSMutableArray array];
    BOOL foundSubcommand = NO;
    for (int i = 1; i < argc; i++) {
        if (argv[i][0] == '-') {
            // Skip option and its value
            if (argv[i][1] == '-' && i + 1 < argc && argv[i + 1][0] != '-') {
                i++;
            }
            continue;
        }
        if (!foundSubcommand) {
            foundSubcommand = YES;
            continue; // skip the subcommand itself
        }
        [args addObject:[NSString stringWithUTF8String:argv[i]]];
    }
    return args;
}

// ── Date parsing ──

NSDate *_Nullable noff_parse_date(NSString *str) {
    if (!str || str.length == 0) return nil;

    // Relative: -7d, -2h, -30m
    if ([str hasPrefix:@"-"] && str.length >= 2) {
        unichar unit = [str characterAtIndex:str.length - 1];
        NSString *numStr = [str substringWithRange:NSMakeRange(1, str.length - 2)];
        NSInteger num = [numStr integerValue];
        if (num > 0) {
            NSTimeInterval interval = 0;
            switch (unit) {
                case 'd': interval = num * 86400; break;
                case 'h': interval = num * 3600; break;
                case 'm': interval = num * 60; break;
                default: break;
            }
            if (interval > 0) {
                return [NSDate dateWithTimeIntervalSinceNow:-interval];
            }
        }
    }

    // ISO 8601 variants
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    iso.formatOptions = NSISO8601DateFormatWithInternetDateTime
                      | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *d = [iso dateFromString:str];
    if (d) return d;

    // Without fractional seconds
    iso.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    d = [iso dateFromString:str];
    if (d) return d;

    // Date-only or datetime without timezone
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.timeZone = [NSTimeZone localTimeZone];
    for (NSString *pattern in @[@"yyyy-MM-dd'T'HH:mm:ss",
                                 @"yyyy-MM-dd'T'HH:mm",
                                 @"yyyy-MM-dd"]) {
        fmt.dateFormat = pattern;
        d = [fmt dateFromString:str];
        if (d) return d;
    }

    return nil;
}

NSString *noff_format_date(NSDate *date) {
    if (!date) return @"";
    // Per-thread cached formatter avoids repeated ICU locale/calendar setup on
    // every native offload response while staying completely lock-free.
    static NSString *const kFmtKey = @"psyche.noff.iso8601FormatDate";
    NSMutableDictionary *td = NSThread.currentThread.threadDictionary;
    NSISO8601DateFormatter *fmt = td[kFmtKey];
    if (!fmt) {
        fmt = [[NSISO8601DateFormatter alloc] init];
        fmt.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        td[kFmtKey] = fmt;
    }
    fmt.timeZone = [NSTimeZone localTimeZone];
    return [fmt stringFromDate:date];
}

// ── All-day event helpers ──  [T-calendar-all-day]

BOOL noff_is_date_only_string(NSString *_Nullable str) {
    if (str.length != 10) return NO;
    // Positional check rather than a formatter: a formatter is lenient about
    // trailing text and would also accept "2026-12-01" as the prefix of a
    // datetime, which is exactly the case this must reject.
    for (NSUInteger i = 0; i < 10; i++) {
        unichar c = [str characterAtIndex:i];
        if (i == 4 || i == 7) {
            if (c != '-') return NO;
        } else if (c < '0' || c > '9') {
            return NO;
        }
    }
    return noff_parse_date(str) != nil;
}

void noff_all_day_bounds(NSDate *start, NSDate *end,
                         NSDate *_Nonnull *_Nonnull outStart,
                         NSDate *_Nonnull *_Nonnull outEnd) {
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *startDay = [cal startOfDayForDate:start];
    NSDate *endDay = [cal startOfDayForDate:end ?: start];
    if ([endDay compare:startDay] == NSOrderedAscending) endDay = startDay;
    // 23:59:59 of the last day = (next midnight) - 1s, via calendar units so a
    // 23h/25h DST day still lands on its own last second.
    NSDate *nextMidnight = [cal dateByAddingUnit:NSCalendarUnitDay value:1 toDate:endDay options:0];
    NSDate *endOfDay = [nextMidnight dateByAddingTimeInterval:-1];
    *outStart = startDay;
    *outEnd = endOfDay ?: endDay;
}

// ── JSON output ──

NSDictionary *noff_json_envelope(NSString *tool, NSString *action, id data) {
    return @{
        @"ok": @YES,
        @"tool": tool,
        @"action": action,
        @"data": data ?: [NSNull null],
        @"timestamp": noff_format_date([NSDate date]),
    };
}

NSDictionary *noff_json_error(NSString *tool, NSString *action,
                               NSString *code, NSString *message) {
    return @{
        @"ok": @NO,
        @"tool": tool,
        @"action": action,
        @"error": @{
            @"code": code,
            @"message": message,
        },
        @"timestamp": noff_format_date([NSDate date]),
    };
}

void noff_emit_json(int fd, NSDictionary *dict, BOOL compact, BOOL quiet) {
    id output = dict;
    if (quiet) {
        // In quiet mode, emit only the "data" field for success, or "error" for failure
        if ([dict[@"ok"] boolValue]) {
            output = dict[@"data"];
        } else {
            output = dict[@"error"];
        }
    }

    if (!output || output == [NSNull null]) {
        dprintf(fd, "{}\n");
        return;
    }

    NSJSONWritingOptions opts = 0;
    if (!compact) {
        opts = NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys;
    }

    NSError *err = nil;
    NSData *json = nil;
    @try {
        json = [NSJSONSerialization dataWithJSONObject:output options:opts error:&err];
    } @catch (NSException *e) {
        NSLog(@"NativeOffloads: JSON serialization exception: %@", e.reason);
    }
    if (!json) {
        dprintf(fd, "{\"error\":\"json_serialization_failed\"}\n");
        return;
    }

    NSString *str = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    dprintf(fd, "%s\n", str.UTF8String);
}

// ── Help output ──

void noff_emit_help(int stderr_fd, NSString *helpText) {
    dprintf(stderr_fd, "%s\n", helpText.UTF8String);
}

// ── Main thread dispatch ──

id _Nullable noff_dispatch_main_sync(id _Nullable (^_Nonnull block)(void)) {
    if ([NSThread isMainThread]) {
        return block();
    }
    __block id result = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        result = block();
    });
    return result;
}

id _Nullable noff_dispatch_main_sync_timeout(NSTimeInterval timeoutSeconds,
                                              BOOL *_Nullable timedOut,
                                              id _Nullable (^_Nonnull block)(void)) {
    if (timedOut) *timedOut = NO;
    // Already on main: a bounded wait is impossible (we'd deadlock waiting on
    // ourselves) and also unnecessary — run inline, matching the unbounded variant.
    if ([NSThread isMainThread]) {
        return block();
    }

    // The result box is heap-allocated and captured by BOTH the async block and
    // this frame, so a late-running block after a timeout writes into a still-live
    // object rather than a dead stack slot.
    NSMutableArray *box = [NSMutableArray arrayWithCapacity:1];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        id r = block();
        @synchronized (box) { if (r) [box addObject:r]; }
        dispatch_semaphore_signal(sem);
    });

    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(timeoutSeconds * NSEC_PER_SEC));
    if (dispatch_semaphore_wait(sem, deadline) != 0) {
        if (timedOut) *timedOut = YES;
        return nil;
    }
    @synchronized (box) { return box.firstObject; }
}

// ── Read stdin ──

// ── Guest stub creation ──

void noff_ensure_guest_stub(const char *guest_path) {
    // Ensure parent directories exist (e.g. /usr/local/bin)
    char parent[256];
    strncpy(parent, guest_path, sizeof(parent) - 1);
    parent[sizeof(parent) - 1] = '\0';

    // Walk through the path and mkdir each component
    for (char *p = parent + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            generic_mkdirat(AT_PWD, parent, 0755);
            *p = '/';
        }
    }

    // Create the stub file with execute permission.
    // O_CREAT without O_EXCL: if it already exists, just opens it.
    struct fd *fd = generic_open(guest_path, O_CREAT_ | O_WRONLY_, 0755);
    if (fd && !IS_ERR(fd)) {
        fd_close(fd);
    }
}

// ── Path resolution ──

NSString *_Nullable noff_resolve_host_path(NSString *guestPath) {
    if (guestPath.length == 0) return nil;

    // Idempotence guard [T-offload-double-path-translate]: exec_handler
    // (native_offload.c) translates every absolute-path argv entry
    // guest→host (bind mounts first, then fakefs data root) BEFORE the
    // in-process handler runs, so `--image <path>`-style arguments arrive
    // here already host-side. Re-mapping such a path nests it under the
    // data root a second time (…/data/private/var/…/data/…) and every
    // read/write on it fails with ENOENT. Any path already inside the app
    // sandbox or the shared app-group container is host-side — return it
    // unchanged. Genuine guest paths (constructed strings, stdin-derived
    // paths that never went through argv translation) still fall through
    // to the mapping below.
    NSString *home = NSHomeDirectory();
    NSString *privateHome = [@"/private" stringByAppendingString:home];
    if ([guestPath hasPrefix:home] || [guestPath hasPrefix:privateHome] ||
        [guestPath hasPrefix:@"/var/mobile/Containers/Shared/"] ||
        [guestPath hasPrefix:@"/private/var/mobile/Containers/Shared/"]) {
        return guestPath;
    }

    // Documents/alpine-rootfs/data/ is the fakefs data root
    NSString *documents = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dataRoot = [documents stringByAppendingPathComponent:@"alpine-rootfs/data"];

    // Strip leading "/" from guest path and append to host data root
    NSString *relative = guestPath;
    while ([relative hasPrefix:@"/"]) {
        relative = [relative substringFromIndex:1];
    }
    return [dataRoot stringByAppendingPathComponent:relative];
}

// ── Read stdin ──

NSString *_Nullable noff_read_stdin(int stdin_fd) {
    if (stdin_fd < 0) return nil;

    NSMutableData *data = [NSMutableData data];
    char buf[4096];
    ssize_t n;

    // Use select with a short timeout to check if data is available
    fd_set fds;
    struct timeval tv = { .tv_sec = 0, .tv_usec = 100000 }; // 100ms
    FD_ZERO(&fds);
    FD_SET(stdin_fd, &fds);

    while (select(stdin_fd + 1, &fds, NULL, NULL, &tv) > 0) {
        n = read(stdin_fd, buf, sizeof(buf));
        if (n <= 0) break;
        [data appendBytes:buf length:n];
        if (data.length > 1024 * 1024) break; // 1MB cap

        FD_ZERO(&fds);
        FD_SET(stdin_fd, &fds);
        tv.tv_sec = 0;
        tv.tv_usec = 50000; // 50ms for subsequent reads
    }

    if (data.length == 0) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// ── ObjC exception safety ──

BOOL noff_try_objc(void (NS_NOESCAPE ^block)(void)) {
    @try {
        block();
        return YES;
    } @catch (NSException *e) {
        NSLog(@"noff_try_objc: caught ObjC exception: %@ — %@", e.name, e.reason);
        return NO;
    }
}

// ── Calling session ──

uint64_t noff_current_fs_context(void) {
    // `current` is iSH's thread-local task: on the handler's guest thread it is
    // the task that exec'd the offloaded binary.
    if (current == NULL || current->group == NULL) return 0;
    return current->group->fs_context;
}

// ── Dispatch-time permission gate ──  [T-offload-dispatch-gate]
//
// Every offload used to be dispatched unconditionally. The Swift tool layer
// checked the FIRST TOKEN of the shell command, but ISHExecutionCoordinator
// runs commands as a `/bin/sh` script, so `sh -c '…'`, `env …`, scripts,
// `;`/`&&` chains, `exec` and absolute paths reached the handler without ever
// matching it. Here the check runs on the guest thread the kernel dispatches
// on, keyed by the same basename `offload_find` uses.
//
// `native_offload_add_handler` takes no user-data pointer, so each name gets
// the shared trampoline and the trampoline looks the real handler up by
// argv[0]'s basename. Registration happens during kernel init, before any
// guest command can run; the lock only protects later lookups.

typedef int (*noff_gated_handler_fn)(int argc, char **argv,
                                     int stdin_fd, int stdout_fd, int stderr_fd);

#define NOFF_GATED_HANDLER_CAP 96

static struct {
    char *name;
    noff_gated_handler_fn handler;
} g_gated_handlers[NOFF_GATED_HANDLER_CAP];
static size_t g_gated_handler_count = 0;
static NSLock *g_gated_lock = nil;
static dispatch_once_t g_gated_lock_once;

static NSLock *noff_gated_lock(void) {
    dispatch_once(&g_gated_lock_once, ^{
        g_gated_lock = [[NSLock alloc] init];
    });
    return g_gated_lock;
}

/// The registered name from an invoked guest path, or NULL.
static const char *noff_gated_basename(const char *invoked) {
    if (invoked == NULL || invoked[0] == '\0') return NULL;
    const char *slash = strrchr(invoked, '/');
    return slash ? slash + 1 : invoked;
}

static noff_gated_handler_fn noff_gated_handler_for(const char *basename) {
    if (basename == NULL) return NULL;
    NSLock *lock = noff_gated_lock();
    [lock lock];
    noff_gated_handler_fn found = NULL;
    for (size_t i = 0; i < g_gated_handler_count; i++) {
        if (strcmp(g_gated_handlers[i].name, basename) == 0) {
            found = g_gated_handlers[i].handler;
            break;
        }
    }
    [lock unlock];
    return found;
}

static int noff_gated_trampoline(int argc, char **argv,
                                 int stdin_fd, int stdout_fd, int stderr_fd) {
    const char *invoked = (argc > 0 && argv != NULL && argv[0] != NULL) ? argv[0] : "";
    const char *basename = noff_gated_basename(invoked);
    noff_gated_handler_fn handler = noff_gated_handler_for(basename);
    if (handler == NULL) {
        // Fail closed: if the invoked name cannot be tied to a registration we
        // must not run an arbitrary handler.
        const char *msg = "offload dispatch blocked: unrecognized command\n";
        if (stderr_fd >= 0) {
            ssize_t ignored = write(stderr_fd, msg, strlen(msg));
            (void)ignored;
        }
        return NOFF_EXIT_ERROR;
    }

    char denial[1024] = {0};
    if (!noff_offload_permission_allowed(basename, denial, sizeof(denial))) {
        NSString *text = denial[0] ? [NSString stringWithUTF8String:denial]
                                   : @"Permission denied";
        NSDictionary *err = noff_json_error([NSString stringWithUTF8String:basename],
                                            @"",
                                            NOFF_ERR_AUTHORIZATION_DENIED,
                                            text);
        noff_emit_json(stdout_fd, err, NO, NO);
        if (stderr_fd >= 0) {
            NSString *line = [text stringByAppendingString:@"\n"];
            ssize_t ignored = write(stderr_fd, line.UTF8String, strlen(line.UTF8String));
            (void)ignored;
        }
        return NOFF_EXIT_AUTH_DENIED;
    }

    return handler(argc, argv, stdin_fd, stdout_fd, stderr_fd);
}

int noff_add_gated_handler(const char *name,
                           int (*handler)(int, char **, int, int, int)) {
    if (name == NULL || handler == NULL || name[0] == '\0') return -1;

    NSLock *lock = noff_gated_lock();
    [lock lock];
    if (g_gated_handler_count >= NOFF_GATED_HANDLER_CAP) {
        [lock unlock];
        NSLog(@"NativeOffloads: gated handler table full, refusing '%s'", name);
        return -2;
    }
    for (size_t i = 0; i < g_gated_handler_count; i++) {
        if (strcmp(g_gated_handlers[i].name, name) == 0) {
            [lock unlock];
            NSLog(@"NativeOffloads: duplicate gated handler '%s'", name);
            return -3;
        }
    }
    g_gated_handlers[g_gated_handler_count].name = strdup(name);
    g_gated_handlers[g_gated_handler_count].handler = handler;
    g_gated_handler_count += 1;
    [lock unlock];

    // Register the trampoline only after the table entry is visible.
    return native_offload_add_handler(name, noff_gated_trampoline);
}

BOOL noff_offload_permission_allowed(const char *command,
                                     char *message, size_t messageLen) {
    if (command == NULL || command[0] == '\0') return NO;
    if (message != NULL && messageLen > 0) message[0] = '\0';

    NSString *name = [NSString stringWithUTF8String:command];
    // MUST run on the handler's guest thread so fs_context identifies the
    // issuing chat.
    NSDictionary *decision = [OffloadDispatchGate evaluateWithCommand:name
                                                           fsContext:noff_current_fs_context()];
    BOOL allowed = [decision[@"allowed"] boolValue];
    if (!allowed && message != NULL && messageLen > 0) {
        id text = decision[@"message"];
        NSString *denial = [text isKindOfClass:[NSString class]]
            ? (NSString *)text
            : @"Permission denied";
        snprintf(message, messageLen, "%s", denial.UTF8String ?: "");
    }
    return allowed;
}
