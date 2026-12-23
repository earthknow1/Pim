#pragma once

#import <Foundation/Foundation.h>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <limits>
#include <unistd.h>

namespace pim {
namespace {
struct Reply {
    NSString *status = @"failed";
    NSString *text = nil;
};

template <class Translate> int serve(Translate translate) {
    const auto parent = getppid();
    // Even a fully JSON-escaped 64 KiB request fits. Drain malformed oversized
    // frames before accepting another request so no suffix can run as a command.
    std::vector<char> line(512 * 1024);
    while (parent != 1 && parent == getppid()) {
        std::cin.getline(line.data(), line.size());
        auto size = std::cin.gcount();
        if (std::cin.bad() || (std::cin.eof() && !size))
            break;
        if (std::cin.fail()) {
            std::cin.clear();
            std::cin.ignore(std::numeric_limits<std::streamsize>::max(), '\n');
            size = 0;
        } else if (!std::cin.eof()) {
            --size;
        }
        @autoreleasepool {
            NSData *data = [NSData dataWithBytesNoCopy:line.data() length:size freeWhenDone:NO];
            NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data
                                                                    options:0
                                                                      error:nil];
            if (![request isKindOfClass:NSDictionary.class])
                request = nil;
            NSString *identifier = request[@"id"];
            NSString *direction = request[@"direction"];
            NSString *input = request[@"text"];
            NSString *style = request[@"style"] ?: @"";
            bool rewrite = [direction isKindOfClass:NSString.class] &&
                ([direction isEqual:@"rewrite-th"] || [direction isEqual:@"rewrite-en"] ||
                 [direction isEqual:@"rewrite"]);
            Reply response;
            if (![identifier isKindOfClass:NSString.class]) {
                identifier = @"";
            } else if ([direction isEqual:@"prepare"] && [input isEqual:@""]) {
                response.status = @"ready";
            } else if ([direction isKindOfClass:NSString.class] &&
                       [style isKindOfClass:NSString.class] && style.length <= 512 &&
                       ![style containsString:@"<|"] &&
                       (rewrite || [direction isEqualToString:@"en-th"] ||
                        [direction isEqualToString:@"th-en"]) &&
                       [input isKindOfClass:NSString.class] &&
                       [input stringByTrimmingCharactersInSet:NSCharacterSet
                                                                  .whitespaceAndNewlineCharacterSet]
                           .length &&
                       ![input containsString:@"<|"]) {
                size_t length = [input lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
                if (length > 65536)
                    response.status = @"tooLong";
                else if (input.UTF8String && std::strlen(input.UTF8String) == length)
                    response = translate(direction.UTF8String, input.UTF8String, rewrite ? style.UTF8String : "");
            }
            NSDictionary *reply =
                response.text
                    ? @{@"id" : identifier, @"status" : response.status, @"text" : response.text}
                    : @{@"id" : identifier, @"status" : response.status};
            NSData *json = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
            memset_s(line.data(), line.size(), 0, line.size());
            if (getppid() != parent || !json ||
                !std::cout.write(static_cast<const char *>(json.bytes), json.length)
                     .put('\n')
                     .flush())
                return 1;
        }
    }
    return std::cin.bad() ? 1 : 0;
}
} // namespace

} // namespace pim
