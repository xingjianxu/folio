// SPDX-License-Identifier: LGPL-2.1-or-later
// Linked into the 7-Zip shared library. No archive-provided filesystem paths
// are opened here. Swift supplies descriptors, validates names and owns output.
#include "Bridge.h"
#include <memory>
#include <vector>
#include <sys/stat.h>
#include <unistd.h>
#include "Common/MyWindows.h"
#include "Common/MyCom.h"
#include "Common/UTFConvert.h"
#include "Windows/PropVariant.h"
#include "7zip/Archive/IArchive.h"
#include "7zip/IPassword.h"

using NWindows::NCOM::CPropVariant;
STDAPI CreateArchiver(const GUID *, const GUID *, void **);

static GUID handler(uint8_t id) {
    return {0x23170F69, 0x40C1, 0x278A, {0x10, 0, 0, 1, 0x10, id, 0, 0}};
}

static HRESULT seekFile(int fd, Int64 offset, UInt32 origin, UInt64 *position) {
    off_t result = lseek(fd, offset, origin);
    if (result < 0) return E_FAIL;
    if (position) *position = result;
    return S_OK;
}

class Input final: public IInStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IInStream, ISequentialInStream)
    int fd;
    FACancel cancel;
    bool owned;
public:
    Input(int fd, FACancel cancel, bool owned): fd(fd), cancel(cancel), owned(owned) {}
    ~Input() { if (owned) close(fd); }
    HRESULT Seek(Int64 offset, UInt32 origin, UInt64 *pos) noexcept override {
        return seekFile(fd, offset, origin, pos);
    }
    HRESULT Read(void *bytes, UInt32 size, UInt32 *done) noexcept override {
        if (done) *done = 0;
        if (cancel()) return E_ABORT;
        ssize_t count;
        do count = read(fd, bytes, size); while (count < 0 && errno == EINTR);
        if (count < 0) return E_FAIL;
        if (done) *done = (UInt32)count;
        return S_OK;
    }
};

class Output final: public IOutStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IOutStream, ISequentialOutStream)
    int fd;
    FACancel cancel;
public:
    Output(int fd, FACancel cancel): fd(fd), cancel(cancel) {}
    HRESULT Seek(Int64 offset, UInt32 origin, UInt64 *pos) noexcept override {
        return seekFile(fd, offset, origin, pos);
    }
    HRESULT SetSize(UInt64 size) noexcept override {
        return size <= INT64_MAX && !ftruncate(fd, size) ? S_OK : E_FAIL;
    }
    HRESULT Write(const void *bytes, UInt32 size, UInt32 *done) noexcept override {
        if (done) *done = 0;
        if (cancel()) return E_ABORT;
        ssize_t count;
        do count = write(fd, bytes, size); while (count < 0 && errno == EINTR);
        if (count < 0 || (size && !count)) return E_FAIL;
        if (done) *done = (UInt32)count;
        return S_OK;
    }
};

struct FAReader {
    CMyComPtr<IInArchive> archive;
    UString password;
    AString name;
    CPropVariant raw;
    FACancel cancel;
    UInt32 count = 0;
    bool requested = false;
    bool sevenZip = false;
    ~FAReader() { if (archive) archive->Close(); password.Wipe_and_Empty(); }
    HRESULT getPassword(BSTR *value) {
        requested = true;
        return password.IsEmpty() ? E_ABORT : StringToBstr(password, value);
    }
    CPropVariant property(UInt32 index, PROPID id) {
        CPropVariant p;
        if (archive->GetProperty(index, id, &p) != S_OK) throw E_FAIL;
        return p;
    }
};

class Opening final: public IArchiveOpenCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IArchiveOpenCallback, ICryptoGetTextPassword)
    FAReader &reader;
public:
    explicit Opening(FAReader &reader): reader(reader) {}
    HRESULT SetTotal(const UInt64 *, const UInt64 *) noexcept override { return S_OK; }
    HRESULT SetCompleted(const UInt64 *, const UInt64 *) noexcept override {
        return reader.cancel() ? E_ABORT : S_OK;
    }
    HRESULT CryptoGetTextPassword(BSTR *password) noexcept override {
        return reader.getPassword(password);
    }
};

FAReader *fa_open(int fd, uint8_t format, const char *password, FACancel cancel, bool *needsPassword) try {
    auto reader = std::make_unique<FAReader>();
    if (!ConvertUTF8ToUnicode(AString(password), reader->password)) return nullptr;
    reader->cancel = cancel;
    reader->sevenZip = format == 7;
    GUID id = handler(format);
    if (CreateArchiver(&id, &IID_IInArchive, (void **)&reader->archive) != S_OK) return nullptr;
    CMyComPtr<IInStream> input = new Input(fd, cancel, false);
    CMyComPtr<IArchiveOpenCallback> open = new Opening(*reader);
    const UInt64 start = 0;
    if (lseek(fd, 0, SEEK_SET) < 0) return nullptr;
    HRESULT result = reader->archive->Open(input, &start, open);
    *needsPassword = reader->requested;
    CPropVariant errors;
    if (result != S_OK || reader->archive->GetArchiveProperty(kpidErrorFlags, &errors) != S_OK ||
        (errors.vt == VT_UI4 && errors.ulVal) ||
        reader->archive->GetNumberOfItems(&reader->count) != S_OK || reader->count > 250000) return nullptr;
    return reader.release();
} catch (...) { return nullptr; }

void fa_close(FAReader *reader) { delete reader; }
uint32_t fa_count(FAReader *reader) { return reader->count; }

static bool flag(const CPropVariant &value) {
    return value.vt == VT_BOOL && value.boolVal != VARIANT_FALSE;
}

// Names are borrowed until the next call. ZIP's private property (ZipPath.inc)
// contains bytes only for entries without usable Unicode metadata.
bool fa_item(FAReader *r, uint32_t index, FAItem *item) try {
    if (index >= r->count) return false;
    r->raw = r->property(index, 0x10001);
    item->legacy = r->raw.vt == VT_BSTR;
    if (item->legacy) {
        item->name = (const char *)r->raw.bstrVal;
        item->length = SysStringByteLen(r->raw.bstrVal);
    } else {
        auto path = r->property(index, kpidPath);
        if (path.vt != VT_BSTR || !path.bstrVal || SysStringLen(path.bstrVal) != wcslen(path.bstrVal)) return false;
        ConvertUnicodeToUTF8(UString(path.bstrVal), r->name);
        item->name = r->name.Ptr();
        item->length = r->name.Len();
    }
    item->directory = flag(r->property(index, kpidIsDir));
    item->encrypted = flag(r->property(index, kpidEncrypted));
    auto size = r->property(index, kpidSize);
    if (!item->directory && size.vt != VT_UI8) return false;
    item->size = item->directory ? 0 : size.uhVal.QuadPart;
    auto pack = r->property(index, kpidPackSize);
    item->packed = pack.vt == VT_UI8 ? pack.uhVal.QuadPart : UINT64_MAX;
    item->block = UINT32_MAX;
    if (r->sevenZip && !item->directory) {
        auto block = r->property(index, kpidBlock);
        if (block.vt == VT_UI4) item->block = block.ulVal;
    }
    auto modified = r->property(index, kpidMTime);
    item->modifiedUnixMillis = INT64_MIN;
    if (modified.vt == VT_FILETIME) {
        const auto &time = modified.filetime;
        const UInt64 ticks = (UInt64(time.dwHighDateTime) << 32) | time.dwLowDateTime;
        item->modifiedUnixMillis = int64_t(ticks / 10000) - 11644473600000LL;
    }
    auto mode = r->property(index, kpidPosixAttrib);
    auto attr = r->property(index, kpidAttrib);
    UInt32 bits = mode.vt == VT_UI4 ? mode.ulVal : 0;
    if (!bits && attr.vt == VT_UI4 && (attr.ulVal & 0x8000)) bits = attr.ulVal >> 16;
    item->unsafeType = ((bits & S_IFMT) && (bits & S_IFMT) != (item->directory ? S_IFDIR : S_IFREG))
        || (attr.vt == VT_UI4 && (attr.ulVal & 0x400))
        || r->property(index, kpidSymLink).vt != VT_EMPTY || r->property(index, kpidHardLink).vt != VT_EMPTY
        || flag(r->property(index, kpidIsAnti));
    return true;
} catch (...) { return false; }

class Extract final: public IArchiveExtractCallback, public ICryptoGetTextPassword,
                     public ISequentialOutStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_3(IArchiveExtractCallback, ICryptoGetTextPassword, ISequentialOutStream)
    FAReader &reader;
    UInt32 target;
    FASink sink;
    void *context;
    bool active = false;
public:
    bool success = false;
    Extract(FAReader &r, UInt32 index, FASink sink, void *context):
        reader(r), target(index), sink(sink), context(context) {}
    HRESULT SetTotal(UInt64) noexcept override { return S_OK; }
    HRESULT SetCompleted(const UInt64 *) noexcept override { return reader.cancel() ? E_ABORT : S_OK; }
    HRESULT CryptoGetTextPassword(BSTR *value) noexcept override { return reader.getPassword(value); }
    HRESULT GetStream(UInt32 index, ISequentialOutStream **out, Int32 mode) noexcept override {
        active = index == target && mode == NArchive::NExtract::NAskMode::kExtract;
        *out = active ? this : nullptr;
        if (active) AddRef();
        return S_OK;
    }
    HRESULT PrepareOperation(Int32) noexcept override { return S_OK; }
    HRESULT SetOperationResult(Int32 result) noexcept override {
        if (result != NArchive::NExtract::NOperationResult::kOK) return E_FAIL;
        if (active) success = true;
        return S_OK;
    }
    HRESULT Write(const void *data, UInt32 size, UInt32 *done) noexcept override {
        if (done) *done = 0;
        if (reader.cancel() || (size && !sink(context, data, size))) return E_ABORT;
        if (done) *done = size;
        return S_OK;
    }
};

bool fa_extract(FAReader *reader, uint32_t index, FASink sink, void *context) try {
    if (index >= reader->count) return false;
    auto *extract = new Extract(*reader, index, sink, context);
    CMyComPtr<IArchiveExtractCallback> callback = extract;
    return reader->archive->Extract(&index, 1, false, callback) == S_OK && extract->success;
} catch (...) { return false; }

struct Source {
    UString path;
    bool directory;
    UInt64 size;
    UInt32 original;
    bool newProps;
};

struct FAWriter { std::vector<Source> items; };
FAWriter *fa_writer() { return new (std::nothrow) FAWriter; }
void fa_free(FAWriter *writer) { delete writer; }
bool fa_add(FAWriter *writer, const char *path, bool directory, uint64_t size, uint32_t original) try {
    Source source = {{}, directory, size, original, path != nullptr};
    if (!path && original == UINT32_MAX) return false;
    if (path && !ConvertUTF8ToUnicode(AString(path), source.path)) return false;
    writer->items.push_back(source);
    return true;
} catch (...) { return false; }

class Update final: public IArchiveUpdateCallback, public ICryptoGetTextPassword2, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IArchiveUpdateCallback, ICryptoGetTextPassword2)
    const std::vector<Source> &items;
    FASource source;
    void *context;
    FACancel cancel;
public:
    UString password;
    Update(FAWriter *w, FASource source, void *context, FACancel cancel):
        items(w->items), source(source), context(context), cancel(cancel) {}
    ~Update() { password.Wipe_and_Empty(); }
    HRESULT SetTotal(UInt64) noexcept override { return S_OK; }
    HRESULT SetCompleted(const UInt64 *) noexcept override { return cancel() ? E_ABORT : S_OK; }
    HRESULT CryptoGetTextPassword2(Int32 *defined, BSTR *value) noexcept override {
        *defined = !password.IsEmpty();
        return StringToBstr(password, value);
    }
    HRESULT GetUpdateItemInfo(UInt32 i, Int32 *data, Int32 *props, UInt32 *original) noexcept override {
        if (i >= items.size()) return E_FAIL;
        if (data) *data = items[i].original == UINT32_MAX;
        if (props) *props = items[i].newProps;
        if (original) *original = items[i].original;
        return S_OK;
    }
    HRESULT GetProperty(UInt32 i, PROPID id, PROPVARIANT *value) noexcept override try {
        if (i >= items.size()) return E_FAIL;
        auto &item = items[i];
        CPropVariant prop;
        switch (id) {
            case kpidPath: prop = item.path; break;
            case kpidIsDir: prop = item.directory; break;
            case kpidSize: prop = item.size; break;
            case kpidPosixAttrib: prop = (UInt32)(item.directory ? S_IFDIR | 0755 : S_IFREG | 0644); break;
            case kpidAttrib: prop = (UInt32)(item.directory ? 16 : 0); break;
            case kpidMTime: {
                UInt64 ticks = ((UInt64)time(nullptr) + 11644473600ULL) * 10000000ULL;
                prop = FILETIME{(UInt32)ticks, (UInt32)(ticks >> 32)};
                break;
            }
        }
        return prop.Detach(value);
    } catch (...) { return E_FAIL; }
    HRESULT GetStream(UInt32 i, ISequentialInStream **out) noexcept override {
        *out = nullptr;
        if (i >= items.size() || cancel()) return E_ABORT;
        if (items[i].directory) return S_OK;
        int fd = source(context, i);
        if (fd < 0) return E_FAIL;
        *out = new (std::nothrow) Input(fd, cancel, true);
        if (!*out) { close(fd); return E_OUTOFMEMORY; }
        (*out)->AddRef();
        return S_OK;
    }
    HRESULT SetOperationResult(Int32 result) noexcept override { return result == 0 ? S_OK : E_FAIL; }
};

bool fa_write(FAWriter *writer, int fd, uint8_t format, uint32_t level, const char *method,
              const char *password, bool hideNames, FAReader *original, FASource source,
              void *context, FACancel cancel) try {
    GUID id = handler(format);
    CMyComPtr<IOutArchive> archive;
    if (original) {
        if (format != 1 || original->archive.QueryInterface(IID_IOutArchive, &archive) != S_OK) return false;
    } else if (CreateArchiver(&id, &IID_IOutArchive, (void **)&archive) != S_OK) return false;
    auto *update = new Update(writer, source, context, cancel);
    CMyComPtr<IArchiveUpdateCallback> callback = update;
    if (!ConvertUTF8ToUnicode(AString(password), update->password)) return false;
    if (format != 0xEE) {
        CMyComPtr<ISetProperties> props;
        if (archive.QueryInterface(IID_ISetProperties, &props) != S_OK) return false;
        const wchar_t *names[6];
        CPropVariant values[6];
        unsigned n = 0;
        names[n] = L"x"; values[n++] = (UInt32)level;
        if (format == 7) {
            // Independent blocks allow previewing one entry without expanding all preceding files.
            names[n] = L"s"; values[n++] = false;
            names[n] = L"he"; values[n++] = hideNames;
            if (level) { names[n] = L"0"; values[n++] = method; }
        } else if (format == 1) {
            if (*password) { names[n] = L"em"; values[n++] = "AES256"; }
            if (level) { names[n] = L"m"; values[n++] = method; }
        }
        if (props->SetProperties(names, values, n) != S_OK) return false;
    }
    CMyComPtr<IOutStream> stream = new Output(fd, cancel);
    return archive->UpdateItems(stream, (UInt32)writer->items.size(), callback) == S_OK;
} catch (...) { return false; }
