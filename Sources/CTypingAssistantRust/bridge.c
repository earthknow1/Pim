// SwiftPM's C target provides the ABI header; the implementation is linked from Cargo.
#include "TypingAssistantRust.h"
#include "RustBuildIdentity.h"
const char ta_rust_build_identity[] = TA_RUST_BUILD_ID;
