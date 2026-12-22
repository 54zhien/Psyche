//
//  FastToolsOffload.m
//  PsycheApp
//
//  Thin Objective-C shim registering native high-speed CLI offloads
//  (psyche-search, psyche-fetch, psyche-json, psyche-archive) behind
//  the standard gated offload dispatcher and forwarding guest signals.
//

#import "FastToolsOffload.h"
#import <Foundation/Foundation.h>
#import "NativeOffloadUtils.h"
#include "kernel/native_offload.h"

#if __has_include("Psyche-Swift.h")
#import "Psyche-Swift.h"
#else
@interface FastToolsOffloadBridge : NSObject
+ (int32_t)runSearchWithArgs:(NSArray<NSString *> * _Nonnull)args
                     stdinFd:(int32_t)stdinFd
                    stdoutFd:(int32_t)stdoutFd
                    stderrFd:(int32_t)stderrFd;
+ (int32_t)runFetchWithArgs:(NSArray<NSString *> * _Nonnull)args
                    stdinFd:(int32_t)stdinFd
                   stdoutFd:(int32_t)stdoutFd
                   stderrFd:(int32_t)stderrFd;
+ (int32_t)runJsonWithArgs:(NSArray<NSString *> * _Nonnull)args
                   stdinFd:(int32_t)stdinFd
                  stdoutFd:(int32_t)stdoutFd
                  stderrFd:(int32_t)stderrFd;
+ (int32_t)runArchiveWithArgs:(NSArray<NSString *> * _Nonnull)args
                      stdinFd:(int32_t)stdinFd
                     stdoutFd:(int32_t)stdoutFd
                     stderrFd:(int32_t)stderrFd;
+ (BOOL)requestAbortForCommand:(NSString * _Nonnull)command;
@end
#endif

static NSArray<NSString *> *fast_tools_args_array(int argc, char **argv) {
    if (argc <= 1 || argv == NULL) return @[];
    NSMutableArray<NSString *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)(argc - 1)];
    for (int i = 1; i < argc; i++) {
        const char *cstr = argv[i] ? argv[i] : "";
        NSString *s = [NSString stringWithUTF8String:cstr];
        if (!s) {
            s = [[NSString alloc] initWithBytes:cstr
                                         length:strlen(cstr)
                                       encoding:NSISOLatin1StringEncoding] ?: @"";
        }
        [arr addObject:s];
    }
    return arr;
}

static int psyche_search_handler(int argc, char **argv,
                                 int stdin_fd, int stdout_fd, int stderr_fd) {
    @autoreleasepool {
        return (int)[FastToolsOffloadBridge runSearchWithArgs:fast_tools_args_array(argc, argv)
                                                      stdinFd:stdin_fd
                                                     stdoutFd:stdout_fd
                                                     stderrFd:stderr_fd];
    }
}

static int psyche_fetch_handler(int argc, char **argv,
                                int stdin_fd, int stdout_fd, int stderr_fd) {
    @autoreleasepool {
        return (int)[FastToolsOffloadBridge runFetchWithArgs:fast_tools_args_array(argc, argv)
                                                     stdinFd:stdin_fd
                                                    stdoutFd:stdout_fd
                                                    stderrFd:stderr_fd];
    }
}

static int psyche_json_handler(int argc, char **argv,
                               int stdin_fd, int stdout_fd, int stderr_fd) {
    @autoreleasepool {
        return (int)[FastToolsOffloadBridge runJsonWithArgs:fast_tools_args_array(argc, argv)
                                                    stdinFd:stdin_fd
                                                   stdoutFd:stdout_fd
                                                   stderrFd:stderr_fd];
    }
}

static int psyche_archive_handler(int argc, char **argv,
                                  int stdin_fd, int stdout_fd, int stderr_fd) {
    @autoreleasepool {
        return (int)[FastToolsOffloadBridge runArchiveWithArgs:fast_tools_args_array(argc, argv)
                                                       stdinFd:stdin_fd
                                                      stdoutFd:stdout_fd
                                                      stderrFd:stderr_fd];
    }
}

static bool psyche_search_abort(int sig)  { (void)sig; return [FastToolsOffloadBridge requestAbortForCommand:@"psyche-search"]; }
static bool psyche_fetch_abort(int sig)   { (void)sig; return [FastToolsOffloadBridge requestAbortForCommand:@"psyche-fetch"]; }
static bool psyche_json_abort(int sig)    { (void)sig; return [FastToolsOffloadBridge requestAbortForCommand:@"psyche-json"]; }
static bool psyche_archive_abort(int sig) { (void)sig; return [FastToolsOffloadBridge requestAbortForCommand:@"psyche-archive"]; }

static void register_one_fast_tool(const char *name,
                                   const char *stub_path,
                                   int (*handler)(int, char **, int, int, int),
                                   native_abort_func abort_fn) {
    int err = noff_add_gated_handler(name, handler);
    if (err == 0) {
        noff_ensure_guest_stub(stub_path);
        if (abort_fn) {
            native_offload_set_abort_handler(name, abort_fn);
        }
        NSLog(@"NativeOffloads: %s handler registered", name);
    } else {
        NSLog(@"NativeOffloads: failed to register %s handler (err=%d)", name, err);
    }
}

void fast_tools_offload_register(void) {
    register_one_fast_tool("psyche-search",  "/usr/local/bin/psyche-search",  psyche_search_handler,  psyche_search_abort);
    register_one_fast_tool("psyche-fetch",   "/usr/local/bin/psyche-fetch",   psyche_fetch_handler,   psyche_fetch_abort);
    register_one_fast_tool("psyche-json",    "/usr/local/bin/psyche-json",    psyche_json_handler,    psyche_json_abort);
    register_one_fast_tool("psyche-archive", "/usr/local/bin/psyche-archive", psyche_archive_handler, psyche_archive_abort);
}
