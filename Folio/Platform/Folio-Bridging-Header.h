#include "../../ThirdParty/7zip/Bridge.h"

// macOS exports ICU's stable C API in libicucore.tbd without the headers.
struct UCharsetDetector;
struct UCharsetMatch;
struct UCharsetDetector *ucsdet_open(int32_t *);
void ucsdet_close(struct UCharsetDetector *);
void ucsdet_setText(struct UCharsetDetector *, const char *, int32_t, int32_t *);
const struct UCharsetMatch **ucsdet_detectAll(struct UCharsetDetector *, int32_t *, int32_t *);
const char *ucsdet_getName(const struct UCharsetMatch *, int32_t *);
int32_t ucsdet_getConfidence(const struct UCharsetMatch *, int32_t *);
