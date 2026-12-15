#include <windows.h>
#include <psapi.h>
#include <winver.h>

#include <cstdio>
#include <cwctype>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

#if !defined(_DLL) || !defined(NDEBUG) || defined(_DEBUG)
#error The probe requires the Release dynamic MSVC runtime (/MD).
#endif

#if defined(_M_IX86)
constexpr char architecture[] = "win-x86";
#elif defined(_M_X64) && !defined(_M_ARM64EC)
constexpr char architecture[] = "win-x64";
#else
#error The probe supports x86 and x64.
#endif

namespace {

constexpr DWORD pathCapacity = 32768;

void exerciseRuntime()
{
    char text[16]{};
    if (std::snprintf(text, sizeof(text), "%d", 14) != 2) {
        throw std::runtime_error("C runtime formatting failed.");
    }

    // Exercise the C++ exception path as well as the streams used for the report.
    try {
        throw std::runtime_error(text);
    } catch (const std::runtime_error& error) {
        if (std::string_view(error.what()) != "14") {
            throw;
        }
    }
}

std::vector<HMODULE> loadedModules()
{
    std::vector<HMODULE> modules(32);
    for (;;) {
        const auto capacity = static_cast<DWORD>(modules.size() * sizeof(HMODULE));
        DWORD needed = 0;
        if (!K32EnumProcessModules(GetCurrentProcess(), modules.data(), capacity, &needed)) {
            throw std::system_error(static_cast<int>(GetLastError()), std::system_category(),
                                    "Enumerating process modules");
        }
        modules.resize(needed / sizeof(HMODULE));
        if (needed <= capacity) {
            return modules;
        }
    }
}

std::wstring modulePath(HMODULE module)
{
    std::wstring path(pathCapacity, L'\0');
    const DWORD length = GetModuleFileNameW(module, path.data(), pathCapacity);
    if (length == 0 || length >= pathCapacity) {
        throw std::system_error(static_cast<int>(GetLastError()), std::system_category(),
                                "Reading a loaded module path");
    }
    path.resize(length);
    return path;
}

std::wstring resolvedPath(const std::wstring& path)
{
    // Opening the file from this process applies its own WOW64 file redirection.
    std::wstring resolved(pathCapacity, L'\0');
    const HANDLE file = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES,
                                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                    nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        return {};
    }

    const DWORD length = GetFinalPathNameByHandleW(file, resolved.data(), pathCapacity,
                                                   FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    CloseHandle(file);
    if (length == 0 || length >= pathCapacity) {
        return {};
    }
    resolved.resize(length);
    return resolved;
}

std::wstring displayPath(const std::wstring& path)
{
    constexpr std::wstring_view extendedUnc = LR"(\\?\UNC\)";
    constexpr std::wstring_view extendedPrefix = LR"(\\?\)";
    if (path.compare(0, extendedUnc.size(), extendedUnc) == 0) {
        return LR"(\\)" + path.substr(extendedUnc.size());
    }
    if (path.compare(0, extendedPrefix.size(), extendedPrefix) == 0) {
        return path.substr(extendedPrefix.size());
    }
    return path;
}

bool isRuntimeModule(std::wstring_view name)
{
    if (name.size() < 4 || name.substr(name.size() - 4) != L".dll") {
        return false;
    }
    if (name == L"ucrtbase.dll" || name == L"ucrtbased.dll") {
        return true;
    }
    constexpr std::wstring_view prefixes[] = {
        L"vcruntime140", L"msvcp140", L"concrt140", L"vcomp140", L"vcamp140",
        L"vccorlib140", L"mfc140", L"mfcm140", L"api-ms-win-crt-"
    };
    for (auto prefix : prefixes) {
        if (name.substr(0, prefix.size()) == prefix) {
            return true;
        }
    }
    return false;
}

void writeJsonString(std::ostream& out, std::wstring_view text)
{
    constexpr char hex[] = "0123456789abcdef";
    out << '"';
    for (wchar_t ch : text) {
        if (ch == L'"' || ch == L'\\') {
            out << '\\' << static_cast<char>(ch);
        } else if (ch >= L' ' && ch <= L'~') {
            out << static_cast<char>(ch);
        } else {
            // JSON can encode Windows UTF-16 paths as escaped code units.
            out << "\\u" << hex[(ch >> 12) & 0xF] << hex[(ch >> 8) & 0xF]
                << hex[(ch >> 4) & 0xF] << hex[ch & 0xF];
        }
    }
    out << '"';
}

void writeFileVersion(std::ostream& out, const std::wstring& path)
{
    DWORD unused = 0;
    const DWORD size = path.empty() ? 0 : GetFileVersionInfoSizeW(path.c_str(), &unused);
    if (size == 0) {
        out << "null";
        return;
    }

    std::vector<unsigned char> data(size);
    void* root = nullptr;
    UINT length = 0;
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data()) ||
        !VerQueryValueW(data.data(), L"\\", &root, &length) ||
        root == nullptr || length < sizeof(VS_FIXEDFILEINFO)) {
        out << "null";
        return;
    }
    const auto& version = *static_cast<const VS_FIXEDFILEINFO*>(root);
    if (version.dwSignature != VS_FFI_SIGNATURE) {
        out << "null";
        return;
    }
    out << '"' << HIWORD(version.dwFileVersionMS) << '.' << LOWORD(version.dwFileVersionMS)
        << '.' << HIWORD(version.dwFileVersionLS) << '.' << LOWORD(version.dwFileVersionLS) << '"';
}

} // namespace

int main()
{
    try {
        exerciseRuntime();
        const auto modules = loadedModules();
        std::cout << "{\"schemaVersion\":1,\"architecture\":\"" << architecture << "\",\"modules\":[";
        bool first = true;
        for (const HMODULE module : modules) {
            const auto path = modulePath(module);
            auto name = path.substr(path.find_last_of(L"\\/") + 1);
            for (auto& ch : name) {
                ch = static_cast<wchar_t>(std::towlower(ch));
            }
            if (!isRuntimeModule(name)) {
                continue;
            }
            if (!first) {
                std::cout << ',';
            }
            first = false;
            const auto resolved = resolvedPath(path);
            std::cout << "{\"name\":";
            writeJsonString(std::cout, name);
            std::cout << ",\"path\":";
            writeJsonString(std::cout, displayPath(resolved.empty() ? path : resolved));
            std::cout << ",\"version\":";
            writeFileVersion(std::cout, resolved);
            std::cout << '}';
        }
        std::cout << "]}\n" << std::flush;
        return std::cout ? 0 : 1;
    } catch (const std::exception& error) {
        std::cerr << "VC14 probe failed: " << error.what() << '\n';
        return 1;
    }
}
