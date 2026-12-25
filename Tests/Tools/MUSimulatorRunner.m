#import <Foundation/Foundation.h>
#include <signal.h>

static NSString *gPrimaryDevice = nil;
static NSString *gDuoDevice = nil;
static NSString *const kTestBundle = @"com.rubycore.mumble.audio-lifecycle-tests";

static void Fail(NSString *message) {
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    exit(1);
}

static NSString *Run(NSString *launchPath, NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *extraEnv, int *exitStatus, BOOL mergeStderr) {
    NSTask *task = [NSTask new];
    task.launchPath = launchPath;
    task.arguments = args;
    if (extraEnv.count) {
        NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
        [env addEntriesFromDictionary:extraEnv];
        task.environment = env;
    }
    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = mergeStderr ? outPipe : [NSPipe pipe];
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) Fail([NSString stringWithFormat:@"Cannot run %@: %@", launchPath, error.localizedDescription]);
    NSData *data = [outPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (exitStatus) *exitStatus = task.terminationStatus;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static int RunInherited(NSString *launchPath, NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *extraEnv) {
    NSTask *task = [NSTask new];
    task.launchPath = launchPath;
    task.arguments = args;
    if (extraEnv.count) {
        NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
        [env addEntriesFromDictionary:extraEnv];
        task.environment = env;
    }
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) Fail([NSString stringWithFormat:@"Cannot run %@: %@", launchPath, error.localizedDescription]);
    [task waitUntilExit];
    return task.terminationStatus;
}

static NSString *Simctl(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *extraEnv, int *status) {
    NSMutableArray<NSString *> *full = [NSMutableArray arrayWithObject:@"simctl"];
    [full addObjectsFromArray:args];
    return Run(@"/usr/bin/xcrun", full, extraEnv, status, NO);
}

static void CleanupDevices(void) {
    for (NSString *device in @[gPrimaryDevice ?: @"", gDuoDevice ?: @""]) {
        if (!device.length) continue;
        int s = 0;
        Simctl(@[@"shutdown", device], nil, &s);
        Simctl(@[@"delete", device], nil, &s);
    }
}

static void HandleSignal(int sig) {
    (void)sig;
    CleanupDevices();
    _exit(128 + sig);
}

static NSArray<NSNumber *> *ParseVersion(NSString *text) {
    NSMutableArray<NSNumber *> *parts = [NSMutableArray array];
    for (NSString *p in [text componentsSeparatedByString:@"."]) [parts addObject:@(p.integerValue)];
    return parts;
}

static NSComparisonResult CompareVersions(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) {
    NSUInteger n = MAX(a.count, b.count);
    for (NSUInteger i = 0; i < n; i++) {
        NSInteger av = i < a.count ? a[i].integerValue : 0;
        NSInteger bv = i < b.count ? b[i].integerValue : 0;
        if (av < bv) return NSOrderedAscending;
        if (av > bv) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

static BOOL VersionAtLeast(NSString *text, NSInteger major, NSInteger minor) {
    return CompareVersions(ParseVersion(text), @[@(major), @(minor)]) != NSOrderedAscending;
}

static id ParseJSON(NSString *raw) {
    NSData *data = [raw dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static NSDictionary *LoadPlist(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    return [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:nil];
}

static void SavePlist(NSDictionary *dict, NSString *path) {
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    if (!data || ![data writeToFile:path atomically:YES]) Fail([NSString stringWithFormat:@"Failed writing plist %@: %@", path, error.localizedDescription]);
}

static int CheckRuntime(void) {
    int status = 0;
    NSDictionary *json = ParseJSON(Simctl(@[@"list", @"runtimes", @"--json"], nil, &status));
    if (status != 0 || ![json isKindOfClass:NSDictionary.class]) return 1;
    for (NSDictionary *r in json[@"runtimes"]) {
        if ([r[@"isAvailable"] boolValue] && [r[@"identifier"] containsString:@".iOS-"] && VersionAtLeast(r[@"version"], 27, 0)) return 0;
    }
    return 1;
}

static NSString *MakeTempDir(NSString *prefix) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", prefix, NSUUID.UUID.UUIDString]];
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
        Fail([NSString stringWithFormat:@"Failed creating temp dir: %@", error.localizedDescription]);
    }
    return dir;
}

static NSString *PrepareIsolatedApp(NSString *sourceApp, NSString *destDir, NSString *displayName, BOOL requireEntitlements) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *srcInfoPath = [sourceApp stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *srcInfo = LoadPlist(srcInfoPath);
    if (!srcInfo) Fail([NSString stringWithFormat:@"Missing Info.plist in %@", sourceApp]);
    if (requireEntitlements) {
        NSString *exe = [sourceApp stringByAppendingPathComponent:srcInfo[@"CFBundleExecutable"] ?: @""];
        NSData *bin = [NSData dataWithContentsOfFile:exe];
        NSData *marker = [@"__entitlements" dataUsingEncoding:NSUTF8StringEncoding];
        if (![srcInfo[@"CFBundleIdentifier"] isEqual:kTestBundle] || !bin || [bin rangeOfData:marker options:0 range:NSMakeRange(0, bin.length)].location == NSNotFound) {
            Fail(@"Build the isolated Simulator host with CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- PRODUCT_BUNDLE_IDENTIFIER=com.rubycore.mumble.audio-lifecycle-tests before running the UI/certificate audit.");
        }
    }
    NSString *destApp = [destDir stringByAppendingPathComponent:@"Mumble.app"];
    [fm removeItemAtPath:destApp error:nil];
    NSError *error = nil;
    if (![fm copyItemAtPath:sourceApp toPath:destApp error:&error]) Fail([NSString stringWithFormat:@"Failed copying app: %@", error.localizedDescription]);
    NSMutableDictionary *info = [LoadPlist([destApp stringByAppendingPathComponent:@"Info.plist"]) mutableCopy];
    info[@"CFBundleIdentifier"] = kTestBundle;
    if (displayName.length) {
        info[@"CFBundleDisplayName"] = displayName;
        [info removeObjectForKey:@"CFBundleURLTypes"];
    }
    SavePlist(info, [destApp stringByAppendingPathComponent:@"Info.plist"]);

    NSString *appex = [destApp stringByAppendingPathComponent:@"PlugIns/MumbleWidgets.appex"];
    NSString *appexPlist = [appex stringByAppendingPathComponent:@"Info.plist"];
    if ([fm fileExistsAtPath:appexPlist]) {
        NSMutableDictionary *ai = [LoadPlist(appexPlist) mutableCopy];
        ai[@"CFBundleIdentifier"] = [kTestBundle stringByAppendingString:@".widgets"];
        SavePlist(ai, appexPlist);
        int cs = 0;
        Run(@"/usr/bin/codesign", @[@"--force", @"--sign", @"-", appex], nil, &cs, YES);
    }
    return destApp;
}

static BOOL FileContainsExactLine(NSString *path, NSString *target) {
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text) return NO;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line isEqualToString:target]) return YES;
    }
    return NO;
}

static int CompileDylib(NSArray<NSString *> *clangArgs, NSMutableString *logOut) {
    int status = 0;
    NSMutableArray<NSString *> *full = [NSMutableArray arrayWithArray:@[@"--sdk", @"iphonesimulator", @"clang"]];
    [full addObjectsFromArray:clangArgs];
    NSString *out = Run(@"/usr/bin/xcrun", full, nil, &status, YES);
    if (logOut && out.length) [logOut appendString:out];
    if (status != 0 && !logOut) fputs(out.UTF8String, stderr);
    return status;
}

static int RunSuite(NSString *root, NSString *mode, NSString *appPath, NSString *device, NSDictionary<NSString *, NSString *> *extraEnv, NSMutableString *logOut) {
    void (^logText)(NSString *) = ^(NSString *s) {
        if (!s.length) return;
        fputs(s.UTF8String, stdout);
        fflush(stdout);
        if (logOut) [logOut appendString:s];
    };
    NSString *tmp = MakeTempDir([@"mumble-" stringByAppendingString:mode]);
    NSString *dylib = nil;
    NSString *displayName = nil;
    NSString *resultName = nil;
    NSString *expectedLine = nil;
    BOOL requireEnt = NO;
    BOOL isDuo = [mode isEqual:@"duo"];
    int maxAttempts = 300;
    NSMutableDictionary<NSString *, NSString *> *launchEnv = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *launchArgs = [NSMutableArray array];

    if ([mode isEqual:@"audio-async"] || [mode isEqual:@"audio-legacy"]) {
        dylib = [tmp stringByAppendingPathComponent:@"MLAudioLifecycleTests.dylib"];
        displayName = @"Mumble Audio Tests";
        resultName = @"audio-lifecycle-results.txt";
        expectedLine = @"ALL TESTS PASSED";
        if (CompileDylib(@[@"-arch", @"arm64", @"-mios-simulator-version-min=27.0", @"-std=c++20", @"-fobjc-arc", @"-dynamiclib", @"-undefined", @"dynamic_lookup",
                           @"-framework", @"UIKit", @"-framework", @"Foundation", @"-framework", @"AVFoundation",
                           [@"-I" stringByAppendingString:[root stringByAppendingPathComponent:@"Source/LibMumble"]],
                           [root stringByAppendingPathComponent:@"Tests/AudioLifecycle/MLAudioLifecycleTests.mm"],
                           [root stringByAppendingPathComponent:@"Tests/AudioRouting/MLVoiceIngressTests.mm"],
                           @"-o", dylib], logOut) != 0) return 1;
        if ([mode isEqual:@"audio-legacy"]) launchEnv[@"SIMCTL_CHILD_ML_AUDIO_TEST_LEGACY"] = @"1";
    } else if ([mode isEqual:@"server-list"]) {
        dylib = [tmp stringByAppendingPathComponent:@"MUServerListTests.dylib"];
        displayName = @"Mumble UI Tests";
        resultName = @"server-list-results.txt";
        expectedLine = @"ALL SERVER LIST TESTS PASSED";
        maxAttempts = 150;
        if (CompileDylib(@[@"-arch", @"arm64", @"-mios-simulator-version-min=27.0", @"-fobjc-arc", @"-dynamiclib", @"-undefined", @"dynamic_lookup",
                           @"-framework", @"UIKit", @"-framework", @"Foundation",
                           [@"-I" stringByAppendingString:[root stringByAppendingPathComponent:@"Source/LibMumble"]],
                           [@"-I" stringByAppendingString:[root stringByAppendingPathComponent:@"Source/Classes"]],
                           [root stringByAppendingPathComponent:@"Tests/ServerList/MUServerListTests.m"],
                           @"-o", dylib], logOut) != 0) return 1;
    } else if ([mode isEqual:@"interface"]) {
        dylib = [tmp stringByAppendingPathComponent:@"MUNativeUIValidation.dylib"];
        displayName = @"Mumble Audio Tests";
        resultName = @"composer-ui-results.txt";
        expectedLine = @"ALL INTERFACE AUDIT CHECKS PASSED";
        requireEnt = YES;
        maxAttempts = 600;
        if (CompileDylib(@[@"-fmodules", @"-fmodules-cache-path=/tmp/mumble-preview-clang-modules", @"-arch", @"arm64", @"-mios-simulator-version-min=27.0",
                           @"-fobjc-arc", @"-dynamiclib", @"-undefined", @"dynamic_lookup",
                           @"-framework", @"UIKit", @"-framework", @"Foundation", @"-framework", @"PhotosUI", @"-framework", @"UniformTypeIdentifiers", @"-framework", @"AVKit",
                           @"-I", [root stringByAppendingPathComponent:@"Source/Classes"],
                           @"-I", [root stringByAppendingPathComponent:@"Source/LibMumble"],
                           [root stringByAppendingPathComponent:@"Tests/UIInterface/MUInterfaceAuditValidation.m"],
                           [root stringByAppendingPathComponent:@"Tests/MessageStore/MUMessageStoreChecks.m"],
                           [root stringByAppendingPathComponent:@"Tests/Credentials/MUCredentialStoreChecks.m"],
                           [root stringByAppendingPathComponent:@"Tests/ConnectionLifecycle/MUConnectionLifecycleChecks.m"],
                           @"-o", dylib], logOut) != 0) return 1;
        NSString *lang = extraEnv[@"MU_UI_TEST_LANGUAGE"] ?: NSProcessInfo.processInfo.environment[@"MU_UI_TEST_LANGUAGE"];
        if (lang.length) {
            launchEnv[@"SIMCTL_CHILD_MU_UI_TEST_LANGUAGE"] = lang;
            [launchArgs addObjectsFromArray:@[@"-AppleLanguages", [NSString stringWithFormat:@"(%@)", lang]]];
        }
        NSString *homeOnly = extraEnv[@"SIMCTL_CHILD_MU_UI_TEST_HOME_ONLY"] ?: NSProcessInfo.processInfo.environment[@"SIMCTL_CHILD_MU_UI_TEST_HOME_ONLY"];
        if (homeOnly.length) launchEnv[@"SIMCTL_CHILD_MU_UI_TEST_HOME_ONLY"] = homeOnly;
    } else if (isDuo) {
        NSDictionary *info = LoadPlist([appPath stringByAppendingPathComponent:@"Info.plist"]);
        if (![info[@"CFBundleIdentifier"] isEqual:kTestBundle]) Fail(@"Build the isolated com.rubycore.mumble.audio-lifecycle-tests host before running the Duo fixture.");
        dylib = [tmp stringByAppendingPathComponent:@"MUDuoLayoutTests.dylib"];
        maxAttempts = 100;
        if (CompileDylib(@[@"-arch", @"arm64", @"-mios-simulator-version-min=27.1", @"-fobjc-arc", @"-dynamiclib", @"-undefined", @"dynamic_lookup",
                           @"-framework", @"UIKit", @"-framework", @"Foundation",
                           @"-I", [root stringByAppendingPathComponent:@"Source/Classes"],
                           @"-I", [root stringByAppendingPathComponent:@"Source/LibMumble"],
                           [root stringByAppendingPathComponent:@"Tests/Duo/MUDuoLayoutTests.m"],
                           @"-o", dylib], logOut) != 0) return 1;
        NSString *onboard = extraEnv[@"MU_DUO_TEST_ONBOARDING"] ?: NSProcessInfo.processInfo.environment[@"MU_DUO_TEST_ONBOARDING"];
        if (onboard.length) launchEnv[@"SIMCTL_CHILD_MU_DUO_TEST_ONBOARDING"] = onboard;
    } else {
        Fail([NSString stringWithFormat:@"Unknown simulator suite mode: %@", mode]);
    }

    NSString *isolatedApp = PrepareIsolatedApp(appPath, tmp, displayName, requireEnt);
    int s = 0;
    Simctl(@[@"terminate", device, kTestBundle], nil, &s);
    NSString *installOut = Simctl(@[@"install", device, isolatedApp], nil, &s);
    if (s != 0) { logText(installOut); return 1; }
    NSString *container = [Simctl(@[@"get_app_container", device, kTestBundle, @"data"], nil, &s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s != 0 || !container.length) Fail(@"Could not locate app data container");
    NSString *docs = [container stringByAppendingPathComponent:@"Documents"];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (isDuo) {
        [fm removeItemAtPath:[docs stringByAppendingPathComponent:@"duo-state.json"] error:nil];
        [fm removeItemAtPath:[docs stringByAppendingPathComponent:@"duo-failure.txt"] error:nil];
        [fm removeItemAtPath:[docs stringByAppendingPathComponent:@"duo-command.txt"] error:nil];
    } else {
        [fm removeItemAtPath:[docs stringByAppendingPathComponent:resultName] error:nil];
    }

    launchEnv[@"SIMCTL_CHILD_DYLD_INSERT_LIBRARIES"] = dylib;
    NSMutableArray<NSString *> *launchCmd = [NSMutableArray arrayWithArray:@[@"launch", device, kTestBundle]];
    [launchCmd addObjectsFromArray:launchArgs];
    logText(Simctl(launchCmd, launchEnv, &s));
    if (s != 0) return 1;

    int result = 1;
    for (int i = 0; i < maxAttempts; i++) {
        if (isDuo) {
            NSString *statePath = [docs stringByAppendingPathComponent:@"duo-state.json"];
            NSString *failPath = [docs stringByAppendingPathComponent:@"duo-failure.txt"];
            if ([fm fileExistsAtPath:statePath]) {
                NSString *raw = [NSString stringWithContentsOfFile:statePath encoding:NSUTF8StringEncoding error:nil] ?: @"";
                logText([raw stringByAppendingString:@"\n"]);
                NSDictionary *state = ParseJSON(raw);
                NSArray *failures = state[@"failures"];
                if (failures.count) {
                    logText([[failures componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]);
                    result = 1;
                } else result = 0;
                break;
            }
            if ([fm fileExistsAtPath:failPath]) {
                logText([NSString stringWithContentsOfFile:failPath encoding:NSUTF8StringEncoding error:nil] ?: @"");
                result = 1;
                break;
            }
        } else {
            NSString *resPath = [docs stringByAppendingPathComponent:resultName];
            if ([fm fileExistsAtPath:resPath]) {
                NSString *raw = [NSString stringWithContentsOfFile:resPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
                logText([raw stringByAppendingString:@"\n"]);
                result = FileContainsExactLine(resPath, expectedLine) ? 0 : 1;
                break;
            }
        }
        usleep(200000);
    }
    Simctl(@[@"terminate", device, kTestBundle], nil, &s);
    if (result != 0 && !isDuo && ![fm fileExistsAtPath:[docs stringByAppendingPathComponent:resultName]]) {
        logText([NSString stringWithFormat:@"Suite %@ did not finish. Temp files: %@\n", mode, tmp]);
    }
    return result;
}

static void CollectReports(NSString *device, NSString *reportsDir, NSString *stage) {
    int s = 0;
    NSString *container = [Simctl(@[@"get_app_container", device, kTestBundle, @"data"], nil, &s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s != 0 || !container.length) return;
    NSString *docs = [container stringByAppendingPathComponent:@"Documents"];
    NSString *dest = [reportsDir stringByAppendingPathComponent:stage];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in [fm contentsOfDirectoryAtPath:docs error:nil]) {
        if ([name hasSuffix:@"-results.txt"] || [name hasSuffix:@".png"] || [name isEqual:@"duo-state.json"] || [name isEqual:@"duo-failure.txt"]) {
            NSString *to = [dest stringByAppendingPathComponent:name];
            [fm removeItemAtPath:to error:nil];
            [fm copyItemAtPath:[docs stringByAppendingPathComponent:name] toPath:to error:nil];
        }
    }
}

static int RunStage(NSString *root, NSString *stage, NSString *mode, NSString *device, NSString *appPath, NSString *reportsDir, NSDictionary<NSString *, NSString *> *extraEnv) {
    NSMutableString *log = [NSMutableString string];
    int rc = RunSuite(root, mode, appPath, device, extraEnv, log);
    [log writeToFile:[reportsDir stringByAppendingPathComponent:[stage stringByAppendingString:@".log"]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    CollectReports(device, reportsDir, stage);
    return rc;
}

static int RunAll(NSString *root, NSString *appPath, NSString *reportsDir) {
    atexit(CleanupDevices);
    signal(SIGINT, HandleSignal);
    signal(SIGTERM, HandleSignal);
    [NSFileManager.defaultManager createDirectoryAtPath:reportsDir withIntermediateDirectories:YES attributes:nil error:nil];

    int s = 0;
    NSDictionary *rtJSON = ParseJSON(Simctl(@[@"list", @"runtimes", @"--json"], nil, &s));
    NSDictionary *dtJSON = ParseJSON(Simctl(@[@"list", @"devicetypes", @"--json"], nil, &s));
    NSString *sdkVer = [Run(@"/usr/bin/xcrun", @[@"--sdk", @"iphonesimulator", @"--show-sdk-version"], nil, &s, NO) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

    NSMutableArray<NSDictionary *> *runtimes = [NSMutableArray array];
    for (NSDictionary *r in rtJSON[@"runtimes"]) {
        if ([r[@"isAvailable"] boolValue] && [r[@"identifier"] containsString:@".iOS-"] && VersionAtLeast(r[@"version"], 27, 0)) [runtimes addObject:r];
    }
    [runtimes sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return CompareVersions(ParseVersion(b[@"version"]), ParseVersion(a[@"version"]));
    }];

    NSArray *fallbackTypes = dtJSON[@"devicetypes"];
    NSString *primaryType = nil, *primaryRuntime = nil, *duoType = nil, *duoRuntime = nil;
    for (NSDictionary *rt in runtimes) {
        NSArray *supported = rt[@"supportedDeviceTypes"] ?: fallbackTypes;
        NSMutableArray<NSDictionary *> *ordinary = [NSMutableArray array];
        NSDictionary *fold = nil;
        for (NSDictionary *t in supported) {
            BOOL isPhone = [t[@"productFamily"] isEqual:@"iPhone"] || [t[@"identifier"] containsString:@".iPhone-"];
            if (!isPhone) continue;
            if ([t[@"name"] containsString:@"Duo"]) { if (!fold) fold = t; }
            else [ordinary addObject:t];
        }
        if (ordinary.count && !primaryType) {
            NSDictionary *pick = nil;
            for (NSDictionary *t in ordinary) if ([t[@"name"] isEqual:@"iPhone 18 Pro"]) { pick = t; break; }
            if (!pick) for (NSDictionary *t in ordinary) if ([t[@"name"] containsString:@"Pro"]) { pick = t; break; }
            if (!pick) pick = ordinary.firstObject;
            primaryType = pick[@"identifier"];
            primaryRuntime = rt[@"identifier"];
        }
        if (fold && !duoType && VersionAtLeast(rt[@"version"], 27, 1) && VersionAtLeast(sdkVer, 27, 1)) {
            duoType = fold[@"identifier"];
            duoRuntime = rt[@"identifier"];
        }
    }
    if (!primaryType) Fail(@"An available iOS 27+ runtime with an iPhone Simulator is required.");

    gPrimaryDevice = [Simctl(@[@"create", @"Mumble Regression", primaryType, primaryRuntime], nil, &s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s != 0 || !gPrimaryDevice.length) Fail(@"Failed creating primary Simulator");
    RunInherited(@"/usr/bin/xcrun", @[@"simctl", @"boot", gPrimaryDevice], nil);
    if (RunInherited(@"/usr/bin/xcrun", @[@"simctl", @"bootstatus", gPrimaryDevice, @"-b"], nil) != 0) return 1;

    if (RunStage(root, @"audio-async", @"audio-async", gPrimaryDevice, appPath, reportsDir, nil) != 0) return 1;
    if (RunStage(root, @"audio-legacy", @"audio-legacy", gPrimaryDevice, appPath, reportsDir, nil) != 0) return 1;
    if (RunStage(root, @"server-list", @"server-list", gPrimaryDevice, appPath, reportsDir, nil) != 0) return 1;
    if (RunStage(root, @"interface", @"interface", gPrimaryDevice, appPath, reportsDir, nil) != 0) return 1;

    if (duoType && duoRuntime) {
        gDuoDevice = [Simctl(@[@"create", @"Mumble Duo Regression", duoType, duoRuntime], nil, &s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (s != 0 || !gDuoDevice.length) Fail(@"Failed creating Duo Simulator");
        RunInherited(@"/usr/bin/xcrun", @[@"simctl", @"boot", gDuoDevice], nil);
        if (RunInherited(@"/usr/bin/xcrun", @[@"simctl", @"bootstatus", gDuoDevice, @"-b"], nil) != 0) return 1;
        if (RunStage(root, @"duo", @"duo", gDuoDevice, appPath, reportsDir, nil) != 0) return 1;
        if (RunStage(root, @"duo-home", @"interface", gDuoDevice, appPath, reportsDir, @{@"SIMCTL_CHILD_MU_UI_TEST_HOME_ONLY": @"1", @"MU_UI_TEST_LANGUAGE": @"de"}) != 0) return 1;
    } else {
        NSString *notice = @"::notice::Duo runtime/device unavailable; single/dual-column resize checks still run in the interface audit.\n";
        fputs(notice.UTF8String, stdout);
        [notice writeToFile:[reportsDir stringByAppendingPathComponent:@"duo-availability.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) Fail(@"Usage: MUSimulatorRunner <check-runtime|all|audio-async|audio-legacy|server-list|interface|duo> [Mumble.app] [reports_dir]");
        NSString *root = NSFileManager.defaultManager.currentDirectoryPath;
        NSString *mode = [NSString stringWithUTF8String:argv[1]];
        if ([mode isEqual:@"check-runtime"]) return CheckRuntime();
        if (argc < 3) Fail(@"Missing path to Mumble.app");
        NSString *appPath = [NSString stringWithUTF8String:argv[2]];
        if ([mode isEqual:@"all"]) {
            NSString *reportsDir = argc >= 4 ? [NSString stringWithUTF8String:argv[3]] : MakeTempDir(@"mumble-simulator-reports");
            return RunAll(root, appPath, reportsDir);
        }
        NSString *device = NSProcessInfo.processInfo.environment[@"MU_TEST_DEVICE"] ?: @"booted";
        return RunSuite(root, mode, appPath, device, nil, nil);
    }
}
