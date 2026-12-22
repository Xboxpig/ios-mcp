#import "MCPOCRWorker.h"
#import "MCPProcessUtil.h"
#import "MCPLogger.h"
#import "MCPOCRRequestContext.h"
#import <ImageIO/ImageIO.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/wait.h>
#include <unistd.h>
#include <math.h>

// SpringBoard may have closed standard descriptors. Keep spawn source FDs away
// from 0/1/2 so subsequent close actions cannot close the remapped child stdio.
static BOOL MCPKeepFDAboveStdio(int *fd) {
    if (*fd >= 3) return YES;
    int moved = fcntl(*fd, F_DUPFD_CLOEXEC, 3);
    if (moved < 0) return NO;
    close(*fd);
    *fd = moved;
    return YES;
}

@implementation MCPOCRWorker {

    pid_t _pid;
    int _fd;
    int _stderrFD;
    NSMutableData *_diagnostics;
    int _exitStatus;
}
- (instancetype)init {
    if ((self = [super init])) { _fd = -1; _pid = -1; _stderrFD = -1; }
    return self;
}
- (void)drainDiagnostics {
    if (_stderrFD < 0) return;
    uint8_t bytes[1024]; ssize_t n;
    while ((n = read(_stderrFD, bytes, sizeof(bytes))) > 0) {
        [_diagnostics appendBytes:bytes length:n];
        if (_diagnostics.length > 4096) [_diagnostics replaceBytesInRange:NSMakeRange(0, _diagnostics.length - 4096) withBytes:NULL length:0];
    }
}
- (void)stopWorker {
    [self drainDiagnostics];
    if (_fd >= 0) { close(_fd); _fd = -1; }
    if (_pid > 0) {
        pid_t status;
        do { status = waitpid(_pid, &_exitStatus, WNOHANG); } while (status < 0 && errno == EINTR);
        if (status == 0) {
            kill(_pid, SIGKILL);
            // Work is actually gone before unlock; never signal a reaped/reused PID.
            while (waitpid(_pid, &_exitStatus, 0) < 0 && errno == EINTR) {}
        }
        _pid = -1;
    }
    [self drainDiagnostics];
    if (_stderrFD >= 0) { close(_stderrFD); _stderrFD = -1; }
}
- (BOOL)startWorker:(NSString *)worker error:(NSString **)error {
    if (_pid > 0) {
        pid_t result;
        do { result = waitpid(_pid, NULL, WNOHANG); } while (result < 0 && errno == EINTR);
        if (result == 0) return YES;
        _pid = -1;
        if (_fd >= 0) { close(_fd); _fd = -1; }
        if (_stderrFD >= 0) { close(_stderrFD); _stderrFD = -1; }
    }
    NSString *path = MCPResolvedJailbreakPath([@"/usr/libexec/ios-mcp" stringByAppendingPathComponent:worker]);
    NSString *resources = MCPResolvedJailbreakPath(@"/usr/share/ios-mcp/paddleocr");
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        if (error) *error = @"OCR: worker is missing or not executable";
        return NO;
    }
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) { if (error) *error = @"OCR: socketpair failed"; return NO; }
    int diagnostics[2];
    if (pipe(diagnostics)) { close(pair[0]); close(pair[1]); if (error) *error = @"OCR: diagnostic pipe failed"; return NO; }
    if (!MCPKeepFDAboveStdio(&pair[0]) || !MCPKeepFDAboveStdio(&pair[1]) ||
        !MCPKeepFDAboveStdio(&diagnostics[0]) || !MCPKeepFDAboveStdio(&diagnostics[1])) {
        close(pair[0]); close(pair[1]); close(diagnostics[0]); close(diagnostics[1]);
        if (error) *error = @"OCR: could not reserve worker IPC descriptors";
        return NO;
    }
    fcntl(diagnostics[0], F_SETFL, O_NONBLOCK);
    fcntl(diagnostics[0], F_SETFD, FD_CLOEXEC); fcntl(diagnostics[1], F_SETFD, FD_CLOEXEC);
    _diagnostics = [NSMutableData data]; _exitStatus = 0;
    int yes = 1;
    setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
    fcntl(pair[0], F_SETFL, O_NONBLOCK);
    fcntl(pair[0], F_SETFD, FD_CLOEXEC); fcntl(pair[1], F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pair[1], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, diagnostics[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, diagnostics[0]);
    posix_spawn_file_actions_addclose(&actions, diagnostics[1]);
    posix_spawn_file_actions_addclose(&actions, pair[0]);
    posix_spawn_file_actions_addclose(&actions, pair[1]);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    char *argv[] = {(char *)path.fileSystemRepresentation, "--resources", (char *)resources.fileSystemRepresentation, NULL};
    // Do not carry tweak injection into the inference subprocess.
    char *env[] = {"PATH=/usr/bin:/bin", "LANG=en_US.UTF-8", NULL};
    int status = posix_spawn(&_pid, path.fileSystemRepresentation, &actions, &attr, argv, env);
    posix_spawnattr_destroy(&attr); posix_spawn_file_actions_destroy(&actions);
    close(pair[1]);
    close(diagnostics[1]);
    if (status) {
        close(pair[0]); close(diagnostics[0]); _pid = -1;
        if (error) *error = [NSString stringWithFormat:@"OCR: worker launch failed: %s", strerror(status)];
        return NO;
    }
    _fd = pair[0];
    _stderrFD = diagnostics[0];
    [MCPLogger log:@"[OCR] worker=%@ started pid=%d", worker, _pid];
    return YES;
}
- (BOOL)transfer:(void *)bytes length:(size_t)length writing:(BOOL)writing context:(MCPOCRRequestContext *)context {
    uint8_t *p = bytes;
    while (length && ![context shouldStop]) {
        [self drainDiagnostics];
        struct pollfd f = {_fd, writing ? POLLOUT : POLLIN, 0};
        int ready = poll(&f, 1, 50);
        // Some jailbreak SpringBoard sandboxes reject poll on AF_UNIX with EPERM.
        // select has the same bounded readiness semantics without a busy loop.
        if (ready < 0 && errno == EPERM && _fd < FD_SETSIZE) {
            f.revents = 0;
            fd_set descriptors; FD_ZERO(&descriptors); FD_SET(_fd, &descriptors);
            struct timeval timeout = {0, 50000};
            ready = select(_fd + 1, writing ? NULL : &descriptors, writing ? &descriptors : NULL, NULL, &timeout);
        }
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || (f.revents & (POLLERR | POLLNVAL))) {
            [_diagnostics appendData:[[NSString stringWithFormat:@"IPC poll failed fd=%d events=%d errno=%d; ", _fd, f.revents, errno] dataUsingEncoding:NSUTF8StringEncoding]];
            return NO;
        }
        if (!ready) continue;
        ssize_t n = writing ? send(_fd, p, length, MSG_DONTWAIT) : recv(_fd, p, length, MSG_DONTWAIT);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) {
            [_diagnostics appendData:[[NSString stringWithFormat:@"IPC %@ failed fd=%d result=%ld errno=%d; ", writing ? @"send" : @"recv", _fd, (long)n, errno] dataUsingEncoding:NSUTF8StringEncoding]];
            return NO;
        }
        p += n; length -= n;
    }
    return length == 0 && ![context shouldStop];
}
- (NSDictionary *)exchange:(NSDictionary *)payload worker:(NSString *)worker context:(MCPOCRRequestContext *)context error:(NSString **)error {
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!data || data.length > 32 * 1024 * 1024) { if (error) *error = @"OCR: request payload too large"; return nil; }
    if (![self startWorker:worker error:error]) return nil;
    uint32_t length = htonl((uint32_t)data.length), responseLength = 0;
    BOOL ok = [self transfer:&length length:4 writing:YES context:context] &&
              [self transfer:(void *)data.bytes length:data.length writing:YES context:context] &&
              [self transfer:&responseLength length:4 writing:NO context:context];
    responseLength = ntohl(responseLength);
    NSMutableData *response = nil;
    if (ok && responseLength > 0 && responseLength <= 1024 * 1024) {
        response = [NSMutableData dataWithLength:responseLength];
        ok = [self transfer:response.mutableBytes length:responseLength writing:NO context:context];
    } else ok = NO;
    if (!ok) {
        NSString *reason = [context shouldStop] ? @"cancelled, disconnected or exceeded 30 second deadline" : @"worker exited or returned invalid IPC (including memory limit)";
        [self stopWorker];
        if (error) *error = [NSString stringWithFormat:@"%@: %@ (status=%d)",worker,reason,_exitStatus];
        return nil;
    }
    NSDictionary *result = [NSJSONSerialization JSONObjectWithData:response options:0 error:nil];
    if (![result isKindOfClass:NSDictionary.class] || result[@"error"] || ![result[@"texts"] isKindOfClass:NSArray.class]) {
        if (error) *error = [result isKindOfClass:NSDictionary.class] && [result[@"error"] isKindOfClass:NSString.class] ? result[@"error"] : @"OCR: invalid worker result";
        [self stopWorker]; return nil;
    }
    // Successful initialization warnings must not pollute a later cancellation error.
    [self drainDiagnostics];
    [_diagnostics setLength:0];
    return result;
}
@end
