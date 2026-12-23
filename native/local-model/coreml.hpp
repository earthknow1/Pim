#pragma once

#import <CoreML/CoreML.h>
#import <Foundation/Foundation.h>

#include <stdexcept>
#include <string>

namespace pim {
using Half = _Float16;
using Array = MLMultiArray *;

inline void require(bool ok, const char *message) {
    if (!ok)
        throw std::runtime_error(message);
}

inline void checked(bool ok, NSError *error) {
    if (!ok)
        throw std::runtime_error(error ? error.localizedDescription.UTF8String
                                       : "Core ML operation failed");
}

inline NSData *mapped(NSString *name, size_t expected) {
    NSError *error = nil;
    NSData *buffer =
        [NSData dataWithContentsOfFile:name options:NSDataReadingMappedAlways error:&error];
    checked(buffer != nil, error);
    require(buffer.length == expected, "Unexpected asset size");
    return buffer;
}

inline Array view(Half *data, NSArray<NSNumber *> *shape) {
    auto strides = [NSMutableArray<NSNumber *> array];
    NSInteger n = 1;
    for (NSNumber *dim in [shape reverseObjectEnumerator]) {
        [strides insertObject:@(n) atIndex:0];
        n *= dim.integerValue;
    }
    NSError *error = nil;
    Array array = [[MLMultiArray alloc] initWithDataPointer:data
                                                      shape:shape
                                                   dataType:MLMultiArrayDataTypeFloat16
                                                    strides:strides
                                                deallocator:nil
                                                      error:&error];
    checked(array != nil, error);
    return array;
}

inline MLModel *loadGroup(NSString *root, int index) {
    auto cfg = [MLModelConfiguration new];
    cfg.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    NSString *name = [NSString stringWithFormat:@"group%d.mlmodelc", index];
    NSURL *url = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:name]];
    NSError *error = nil;
    MLModel *model = [MLModel modelWithContentsOfURL:url configuration:cfg error:&error];
    checked(model != nil, error);
    return model;
}

} // namespace pim
