/* picomatch, the regex engine behind Bolt's `regex` std module. Input = pattern NUL subject.
 * Same call sequence as btregex_compile / eval in bolt/boltstd/boltstd_regex.c. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "boltstd/picomatch/picomatch.h"

int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
	char* buf = (char*)malloc(size + 2);
	if (!buf) return 0;
	memcpy(buf, data, size);
	buf[size] = 0;
	buf[size + 1] = 0;
	const char* pattern = buf;
	size_t plen = strlen(pattern);
	const char* subject = plen < size ? buf + plen + 1 : buf + size + 1;
	int slen = (int)strlen(subject);

	const char* err = NULL;
	int rsize = pm_expsize(pattern, &err);
	/* boltstd_regex.c returns the error instead of compiling when pm_expsize returns 0 */
	if (rsize == 0) { free(buf); return 0; }

	pm_Regex* re = (pm_Regex*)malloc((size_t)rsize);
	if (re && pm_compile(re, rsize, pattern)) {
		int ngroups = pm_getgroups(re);
		pm_Group* groups = (pm_Group*)calloc(ngroups > 0 ? (size_t)ngroups : 1, sizeof(pm_Group));
		if (groups) {
			int remainder = 0;
			pm_match(re, subject, slen, groups, ngroups, &remainder);
			/* the `all`/iterating path in boltstd_regex.c re-matches after the remainder */
			int pos = 0, guard = 0;
			while (pos < slen && guard++ < 64) {
				memset(groups, 0, sizeof(pm_Group) * (size_t)(ngroups > 0 ? ngroups : 1));
				remainder = 0;
				if (!pm_match(re, subject + pos, slen - pos, groups, ngroups, &remainder) || remainder <= 0) break;
				pos += remainder;
			}
			free(groups);
		}
	} else if (re) {
		(void)pm_geterror(re);
	}
	free(re);
	free(buf);
	return 0;
}
