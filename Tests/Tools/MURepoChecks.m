#import <Foundation/Foundation.h>

static void Fail(NSString *message) {
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    exit(1);
}

static NSString *RunCommand(NSString *launchPath, NSArray<NSString *> *args, int *exitStatus) {
    NSTask *task = [NSTask new];
    task.launchPath = launchPath;
    task.arguments = args;
    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = [NSPipe pipe];
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) Fail([NSString stringWithFormat:@"Failed to launch %@: %@", launchPath, error.localizedDescription]);
    NSData *data = [outPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (exitStatus) *exitStatus = task.terminationStatus;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static NSArray<NSString *> *FilesUnder(NSString *root, NSSet<NSString *> *extensions) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSDirectoryEnumerator<NSString *> *en = [NSFileManager.defaultManager enumeratorAtPath:root];
    for (NSString *rel in en) {
        NSString *full = [root stringByAppendingPathComponent:rel];
        BOOL isDir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:full isDirectory:&isDir] || isDir) continue;
        if (!extensions || [extensions containsObject:full.pathExtension]) [out addObject:full.stringByStandardizingPath];
    }
    return [out sortedArrayUsingSelector:@selector(compare:)];
}

static NSDictionary *LoadPlist(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) Fail([NSString stringWithFormat:@"Cannot read plist: %@", path]);
    NSError *error = nil;
    id obj = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:&error];
    if (![obj isKindOfClass:NSDictionary.class]) Fail([NSString stringWithFormat:@"Invalid plist %@: %@", path, error.localizedDescription]);
    return obj;
}

static NSString *ResolveLocalPath(NSString *identifier, NSDictionary *objects, NSDictionary<NSString *, NSString *> *parents, NSString *root) {
    NSDictionary *obj = objects[identifier];
    NSString *tree = obj[@"sourceTree"] ?: @"<group>";
    if ([tree isEqual:@"SDKROOT"] || [tree isEqual:@"BUILT_PRODUCTS_DIR"] || [tree isEqual:@"DEVELOPER_DIR"]) return nil;
    if (![tree isEqual:@"<group>"] && ![tree isEqual:@"SOURCE_ROOT"]) Fail([NSString stringWithFormat:@"Unexpected source tree: %@", tree]);
    NSString *parent = parents[identifier];
    NSString *base = ([tree isEqual:@"SOURCE_ROOT"] || !parent) ? root : ResolveLocalPath(parent, objects, parents, root);
    if (!base) Fail([NSString stringWithFormat:@"Local file inside an external group: %@", identifier]);
    NSString *rel = obj[@"path"] ?: @"";
    return (rel.length ? [base stringByAppendingPathComponent:rel] : base).stringByStandardizingPath;
}

static void CheckReferences(id value, NSDictionary *objects, NSSet<NSString *> *refKeys, NSSet<NSString *> *refLists) {
    if ([value isKindOfClass:NSDictionary.class]) {
        for (NSString *key in (NSDictionary *)value) {
            id item = value[key];
            if ([refKeys containsObject:key] && !objects[item]) Fail([NSString stringWithFormat:@"Dangling project reference: %@=%@", key, item]);
            if ([refLists containsObject:key]) {
                for (id ref in (NSArray *)item) {
                    if (!objects[ref]) Fail([NSString stringWithFormat:@"Dangling project list entry: %@=%@", key, ref]);
                }
            }
            CheckReferences(item, objects, refKeys, refLists);
        }
    } else if ([value isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)value) CheckReferences(item, objects, refKeys, refLists);
    }
}

static void VisitReachable(id value, NSDictionary *objects, NSMutableSet<NSString *> *reachable) {
    if ([value isKindOfClass:NSString.class]) {
        if (objects[value] && ![reachable containsObject:value]) {
            [reachable addObject:value];
            VisitReachable(objects[value], objects, reachable);
        }
    } else if ([value isKindOfClass:NSDictionary.class]) {
        for (id item in [(NSDictionary *)value allValues]) VisitReachable(item, objects, reachable);
    } else if ([value isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)value) VisitReachable(item, objects, reachable);
    }
}

static BOOL PathIsUnderDirectory(NSString *path, NSString *dir) {
    NSString *prefix = [dir hasSuffix:@"/"] ? dir : [dir stringByAppendingString:@"/"];
    return [path isEqualToString:dir] || [path hasPrefix:prefix];
}

static void CheckProject(NSString *root) {
    NSString *pbxproj = [root stringByAppendingPathComponent:@"Mumble.xcodeproj/project.pbxproj"];
    NSDictionary *project = LoadPlist(pbxproj);
    NSDictionary *objects = project[@"objects"];
    NSSet *refKeys = [NSSet setWithArray:@[@"fileRef", @"mainGroup", @"productReference", @"buildConfigurationList", @"baseConfigurationReference", @"target", @"targetProxy", @"remoteRef", @"containerPortal", @"ProjectRef", @"ProductGroup"]];
    NSSet *refLists = [NSSet setWithArray:@[@"children", @"files", @"buildPhases", @"dependencies", @"targets", @"buildConfigurations"]];
    CheckReferences(project, objects, refKeys, refLists);

    NSMutableSet<NSString *> *reachable = [NSMutableSet set];
    VisitReachable(project[@"rootObject"], objects, reachable);
    if (reachable.count != objects.count) {
        NSMutableSet *orphans = [NSMutableSet setWithArray:objects.allKeys];
        [orphans minusSet:reachable];
        Fail([NSString stringWithFormat:@"Orphan project objects: %@", orphans.allObjects]);
    }

    NSMutableDictionary<NSString *, NSString *> *parents = [NSMutableDictionary dictionary];
    for (NSString *identifier in objects) {
        for (NSString *child in objects[identifier][@"children"]) {
            if (parents[child]) Fail([NSString stringWithFormat:@"File belongs to multiple project groups: %@", child]);
            parents[child] = identifier;
        }
    }

    NSMutableDictionary<NSString *, NSString *> *files = [NSMutableDictionary dictionary];
    NSString *generated = [root stringByAppendingPathComponent:@"Dependencies/Generated"].stringByStandardizingPath;
    for (NSString *identifier in objects) {
        NSDictionary *obj = objects[identifier];
        NSString *isa = obj[@"isa"];
        if ([isa isEqual:@"PBXFileReference"]) {
            NSString *path = ResolveLocalPath(identifier, objects, parents, root);
            if (path) {
                if (!PathIsUnderDirectory(path, generated) && ![NSFileManager.defaultManager fileExistsAtPath:path]) {
                    Fail([NSString stringWithFormat:@"Missing file: %@", path]);
                }
                files[identifier] = path;
            }
        } else if ([isa isEqual:@"PBXGroup"] || [isa isEqual:@"PBXVariantGroup"]) {
            if (![obj[@"children"] count]) Fail([NSString stringWithFormat:@"Empty project group: %@", obj[@"name"] ?: identifier]);
        }
    }

    NSDictionary *app = nil;
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    for (NSDictionary *obj in objects.allValues) {
        if ([obj[@"isa"] isEqual:@"PBXNativeTarget"]) {
            [targets addObject:obj];
            if ([obj[@"name"] isEqual:@"Mumble"]) app = obj;
        }
    }
    if (!app) Fail(@"Missing Mumble native target");

    NSMutableSet<NSString *> *compiled = [NSMutableSet set];
    NSMutableSet<NSString *> *swiftCompiled = [NSMutableSet set];
    NSMutableSet<NSString *> *packaged = [NSMutableSet set];
    for (NSString *phaseID in app[@"buildPhases"]) {
        NSDictionary *phase = objects[phaseID];
        NSString *kind = phase[@"isa"];
        for (NSString *bf in phase[@"files"]) {
            NSString *ref = objects[bf][@"fileRef"];
            if ([kind isEqual:@"PBXSourcesBuildPhase"]) {
                NSString *path = files[ref];
                if ([path.pathExtension isEqual:@"swift"]) [swiftCompiled addObject:path];
                else if (path) [compiled addObject:path];
            } else if ([kind isEqual:@"PBXResourcesBuildPhase"]) {
                if ([objects[ref][@"isa"] isEqual:@"PBXVariantGroup"]) {
                    for (NSString *child in objects[ref][@"children"]) if (files[child]) [packaged addObject:files[child]];
                } else if (files[ref]) {
                    [packaged addObject:files[ref]];
                }
            }
        }
    }
    for (NSDictionary *target in targets) {
        if (target == app) continue;
        for (NSString *phaseID in target[@"buildPhases"]) {
            NSDictionary *phase = objects[phaseID];
            if (![phase[@"isa"] isEqual:@"PBXSourcesBuildPhase"]) continue;
            for (NSString *bf in phase[@"files"]) {
                NSString *path = files[objects[bf][@"fileRef"]];
                if ([path.pathExtension isEqual:@"swift"]) [swiftCompiled addObject:path];
            }
        }
    }

    NSString *sourceDir = [root stringByAppendingPathComponent:@"Source"];
    NSSet *sourceFiles = [NSSet setWithArray:FilesUnder(sourceDir, [NSSet setWithArray:@[@"m", @"mm"]])];
    NSSet *swiftFiles = [NSSet setWithArray:FilesUnder(sourceDir, [NSSet setWithObject:@"swift"])];
    if (![compiled isEqualToSet:sourceFiles]) Fail([NSString stringWithFormat:@"Compiled/source mismatch:\n  compiled=%@\n  disk=%@", compiled, sourceFiles]);
    if (![swiftCompiled isEqualToSet:swiftFiles]) Fail([NSString stringWithFormat:@"Compiled/Swift mismatch:\n  compiled=%@\n  disk=%@", swiftCompiled, swiftFiles]);

    NSString *resDir = [root stringByAppendingPathComponent:@"Resources"];
    NSSet *ignored = [NSSet setWithArray:@[@"README", @"Mumble-Translations-LICENSE.txt", @".DS_Store"]];
    for (NSString *path in FilesUnder(resDir, nil)) {
        if ([ignored containsObject:path.lastPathComponent]) continue;
        BOOL covered = NO;
        for (NSString *pkg in packaged) {
            if (PathIsUnderDirectory(path, pkg)) { covered = YES; break; }
        }
        if (!covered) Fail([NSString stringWithFormat:@"Unpackaged resource: %@", path]);
    }
    printf("PASS project: %lu valid objects, %lu app sources, %lu swift sources, %lu packaged resources\n",
           (unsigned long)objects.count, (unsigned long)compiled.count, (unsigned long)swiftCompiled.count, (unsigned long)packaged.count);
}

static NSString *DecodeStringsFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) Fail([NSString stringWithFormat:@"Cannot read strings file: %@", path]);
    const uint8_t *bytes = data.bytes;
    if (data.length >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
        return [[NSString alloc] initWithData:data encoding:NSUTF16StringEncoding] ?: @"";
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static NSDictionary<NSString *, NSString *> *ReadStrings(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) Fail([NSString stringWithFormat:@"Cannot read strings file: %@", path]);
    NSError *error = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:&error];
    if (![plist isKindOfClass:NSDictionary.class]) Fail([NSString stringWithFormat:@"Invalid strings file %@: %@", path, error.localizedDescription]);

    const uint8_t *bytes = data.bytes;
    BOOL isBinaryOrXML = (data.length >= 6 && memcmp(bytes, "bplist", 6) == 0) || (data.length >= 5 && memcmp(bytes, "<?xml", 5) == 0);
    if (!isBinaryOrXML) {
        NSString *text = DecodeStringsFile(path);
        NSRegularExpression *pairRe = [NSRegularExpression regularExpressionWithPattern:@"\"((?:[^\"\\\\]|\\\\.)*)\"\\s*=\\s*\"((?:[^\"\\\\]|\\\\.)*)\"\\s*;" options:0 error:nil];
        NSArray<NSTextCheckingResult *> *matches = [pairRe matchesInString:text options:0 range:NSMakeRange(0, text.length)];
        NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:matches.count];
        for (NSTextCheckingResult *m in matches) {
            NSString *rawKey = [text substringWithRange:[m rangeAtIndex:1]];
            if ([seen containsObject:rawKey]) Fail([NSString stringWithFormat:@"Duplicate key '%@' in %@", rawKey, path]);
            [seen addObject:rawKey];
        }
    }
    return plist;
}

static NSCountedSet<NSString *> *FormatSignature(NSString *text) {
    static NSRegularExpression *fmtRe = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmtRe = [NSRegularExpression regularExpressionWithPattern:@"%(?:(\\d+)\\$)?([-+ #0]*(?:\\d+|\\*)?(?:\\.(?:\\d+|\\*))?(?:hh|ll|h|l|z|t|j)?[@diuoxXfFeEgGaAcsp])" options:0 error:nil];
    });
    NSString *cleaned = [text stringByReplacingOccurrencesOfString:@"%%" withString:@""];
    NSCountedSet<NSString *> *sig = [NSCountedSet set];
    NSArray<NSTextCheckingResult *> *matches = [fmtRe matchesInString:cleaned options:0 range:NSMakeRange(0, cleaned.length)];
    for (NSUInteger i = 0; i < matches.count; i++) {
        NSTextCheckingResult *m = matches[i];
        NSRange posRange = [m rangeAtIndex:1];
        NSUInteger position = posRange.location != NSNotFound ? (NSUInteger)[[cleaned substringWithRange:posRange] integerValue] : (i + 1);
        NSString *spec = [cleaned substringWithRange:[m rangeAtIndex:2]];
        [sig addObject:[NSString stringWithFormat:@"%lu:%@", (unsigned long)position, spec]];
    }
    return sig;
}

static void CheckStringsFolder(NSString *folder, NSDictionary *info) {
    NSArray<NSString *> *languages = [@[@"en", @"zh-Hans", @"zh-Hant", @"ja", @"ko", @"de", @"fr", @"es", @"pt-BR", @"it", @"ru", @"da"] sortedArrayUsingSelector:@selector(compare:)];
    if (![info[@"CFBundleDevelopmentRegion"] isEqual:@"en"]) Fail(@"Invalid development language");
    if (![info[@"UIPrefersShowingLanguageSettings"] boolValue]) Fail(@"System language setting is not enabled");
    for (NSString *lang in languages) {
        NSString *lproj = [folder stringByAppendingPathComponent:[lang stringByAppendingString:@".lproj"]];
        if (![NSFileManager.defaultManager fileExistsAtPath:lproj]) Fail([NSString stringWithFormat:@"Missing language bundle: %@", lproj]);
    }
    NSDictionary *english = ReadStrings([folder stringByAppendingPathComponent:@"en.lproj/Localizable.strings"]);
    NSSet *englishKeys = [NSSet setWithArray:english.allKeys];
    NSRegularExpression *mnemonicRe = [NSRegularExpression regularExpressionWithPattern:@"[(（]\\s*&?[A-Za-z]\\s*[)）]" options:0 error:nil];

    for (NSString *lang in languages) {
        NSDictionary<NSString *, NSString *> *strings = ReadStrings([folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.lproj/Localizable.strings", lang]]);
        if (![[NSSet setWithArray:strings.allKeys] isEqualToSet:englishKeys]) Fail([NSString stringWithFormat:@"Key coverage differs for %@", lang]);
        for (NSString *key in strings) {
            NSString *val = strings[key];
            if (![val stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
                Fail([NSString stringWithFormat:@"Empty translation: %@: %@", lang, key]);
            }
            if ([mnemonicRe numberOfMatchesInString:val options:0 range:NSMakeRange(0, val.length)]) {
                Fail([NSString stringWithFormat:@"Desktop shortcut marker: %@: %@: %@", lang, key, val]);
            }
            if (![FormatSignature(key) isEqual:FormatSignature(val)]) {
                Fail([NSString stringWithFormat:@"Format mismatch: %@: %@: %@", lang, key, val]);
            }
        }
        NSDictionary *privacy = ReadStrings([folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.lproj/InfoPlist.strings", lang]]);
        for (NSString *pkey in @[@"NSMicrophoneUsageDescription", @"NSLocalNetworkUsageDescription"]) {
            if (![privacy[pkey] length]) Fail([NSString stringWithFormat:@"Missing permission translation: %@: %@", lang, pkey]);
        }
        printf("PASS %s: %lu interface strings and permission prompts\n", lang.UTF8String, (unsigned long)strings.count);
    }
}

static void CheckLocalizations(NSString *root, NSString *appPath) {
    NSArray<NSString *> *sources = FilesUnder([root stringByAppendingPathComponent:@"Source"], [NSSet setWithArray:@[@"m", @"mm", @"h"]]);
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"mumble-l10n-%@", NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
    int status = 0;
    NSMutableArray<NSString *> *args = [NSMutableArray arrayWithArray:@[@"genstrings", @"-o", tmpDir]];
    [args addObjectsFromArray:sources];
    RunCommand(@"/usr/bin/xcrun", args, &status);
    if (status != 0) {
        [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
        Fail(@"genstrings failed");
    }
    NSDictionary *extracted = ReadStrings([tmpDir stringByAppendingPathComponent:@"Localizable.strings"]);
    [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];

    NSDictionary *english = ReadStrings([root stringByAppendingPathComponent:@"Resources/en.lproj/Localizable.strings"]);
    NSSet *ek = [NSSet setWithArray:extracted.allKeys], *rk = [NSSet setWithArray:english.allKeys];
    if (![ek isEqualToSet:rk]) {
        NSMutableSet *missing = [ek mutableCopy]; [missing minusSet:rk];
        NSMutableSet *extra = [rk mutableCopy]; [extra minusSet:ek];
        Fail([NSString stringWithFormat:@"Source/resource key mismatch: missing=%@ extra=%@", missing.allObjects, extra.allObjects]);
    }
    printf("PASS source: all %lu extracted strings are translated\n", (unsigned long)extracted.count);
    CheckStringsFolder([root stringByAppendingPathComponent:@"Resources"], LoadPlist([root stringByAppendingPathComponent:@"Source/Info.plist"]));
    if (appPath.length) {
        CheckStringsFolder(appPath, LoadPlist([appPath stringByAppendingPathComponent:@"Info.plist"]));
    }
}

static void UpdateLicenses(NSString *root) {
    NSString *legalPath = [root stringByAppendingPathComponent:@"Resources/Legal.txt"];
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:legalPath encoding:NSUTF8StringEncoding error:&error];
    if (!text) Fail([NSString stringWithFormat:@"Cannot read %@: %@", legalPath, error.localizedDescription]);
    NSString *begin = @"<!-- libmumble licenses begin -->";
    NSString *end = @"<!-- libmumble licenses end -->";
    NSRange rBegin = [text rangeOfString:begin], rEnd = [text rangeOfString:end];
    if (rBegin.location == NSNotFound || rEnd.location == NSNotFound || rEnd.location < rBegin.location) Fail(@"Missing license section markers in Legal.txt");

    NSMutableString *notices = [NSMutableString stringWithFormat:@"%@\n", begin];
    NSArray<NSString *> *names = @[@"libmumble", @"ipxx", @"quickpool", @"openssl", @"opus", @"speexdsp", @"protobuf", @"abseil", @"utf8-range"];
    for (NSString *name in names) {
        NSString *noticePath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"Dependencies/Generated/licenses/%@.txt", name]];
        NSString *notice = [NSString stringWithContentsOfFile:noticePath encoding:NSUTF8StringEncoding error:&error];
        if (!notice) Fail([NSString stringWithFormat:@"Missing license file %@: %@", noticePath, error.localizedDescription]);
        NSString *trimmed = [notice stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
        [notices appendFormat:@"\n### %@\n\n```\n%@\n```\n\n---\n", name, trimmed];
    }
    [notices appendString:end];
    NSRange replaceRange = NSMakeRange(rBegin.location, (rEnd.location + rEnd.length) - rBegin.location);
    NSString *updated = [text stringByReplacingCharactersInRange:replaceRange withString:notices];
    if (![updated writeToFile:legalPath atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        Fail([NSString stringWithFormat:@"Cannot write %@: %@", legalPath, error.localizedDescription]);
    }
    printf("PASS licenses: refreshed %lu notices in Resources/Legal.txt\n", (unsigned long)names.count);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) Fail(@"Usage: MURepoChecks <project|localizations [--app PATH]|licenses>");
        NSString *root = NSFileManager.defaultManager.currentDirectoryPath;
        NSString *cmd = [NSString stringWithUTF8String:argv[1]];
        if ([cmd isEqual:@"project"]) {
            CheckProject(root);
        } else if ([cmd isEqual:@"localizations"]) {
            NSString *appPath = nil;
            for (int i = 2; i < argc; i++) {
                if (strcmp(argv[i], "--app") == 0 && i + 1 < argc) appPath = [NSString stringWithUTF8String:argv[++i]];
            }
            CheckLocalizations(root, appPath);
        } else if ([cmd isEqual:@"licenses"]) {
            UpdateLicenses(root);
        } else {
            Fail([NSString stringWithFormat:@"Unknown subcommand: %@", cmd]);
        }
    }
    return 0;
}
