//
//  SZKEngineCoreInternal.hpp
//  SevenZipKit
//
//  Shared between the C++ translation units only. Unlike SZKEngineCore.hpp,
//  this one does speak 7-Zip types, so it must never reach an Obj-C file.
//

#ifndef SZKEngineCoreInternal_hpp
#define SZKEngineCoreInternal_hpp

#include <cstring>

#include "SZKEngineCore.hpp"

#include "Common/MyString.h"

class CCodecs;

namespace szk {

/// The process-wide codec and handler registry, created on first use.
/// Returns nullptr if the engine failed to start.
CCodecs *SharedCodecs();

/// Converts a 7-Zip UString to the raw UTF-32LE bytes the Obj-C layer decodes.
Text TextFromUString(const UString &s);

/// Replaces `text` with `length` wide characters from `wide`, reusing the
/// vector's existing capacity instead of building a temporary UString/Text.
inline void AssignTextFromWide(Text &text, const wchar_t *wide, std::size_t length)
{
    text.resize(length * sizeof(wchar_t));
    if (!text.empty()) {
        std::memcpy(text.data(), wide, text.size());
    }
}

inline void AssignTextFromWide(Text &text, const wchar_t *wide)
{
    AssignTextFromWide(text, wide, wide ? MyStringLen(wide) : 0);
}

/// Not an overload: a BSTR is a plain `wchar_t *` to the compiler, and reading
/// the length in front of one that is not a BSTR reads someone else's memory.
inline void AssignTextFromBSTR(Text &text, BSTR bstr)
{
    AssignTextFromWide(text, bstr, bstr ? SysStringLen(bstr) : 0);
}

}  // namespace szk

#endif /* SZKEngineCoreInternal_hpp */
