static const char* kProtocolName = "R2";
static const int kProtocolId = 2;
#ifdef _WIN64
static const char* kDefaultOrigDll = "uplay_r2_orig64.dll";
#else
static const char* kDefaultOrigDll = "uplay_r2_orig32.dll";
#endif

#include "uplay_ach_common.h"

typedef int(__cdecl* FnUpcAchievementUnlock)(void*, unsigned int, void*, void*);

extern "C" {

__declspec(dllexport) int __cdecl UPC_AchievementUnlock(void* inContext, unsigned int inId, void* inOptCallback, void* inOptCallbackData) {
    HMODULE orig = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        InitProxyLocked();
        RecordAchievementLocked(inId, "UPC_AchievementUnlock");
        orig = g_hOrig;
    }
    if (orig) {
        auto fn = reinterpret_cast<FnUpcAchievementUnlock>(GetProcAddress(orig, "UPC_AchievementUnlock"));
        if (fn) return fn(inContext, inId, inOptCallback, inOptCallbackData);
    }
    return 0; // UPC_Result_Ok
}

} // extern "C"
