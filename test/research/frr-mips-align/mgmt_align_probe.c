/*
 * Minimal probe for the FRR mgmt_msg send-side alignment defect.
 * Calls the real libfrr mgmt_msg_send_msg() with a 1-byte message followed
 * by a 4-byte message.  The second header is appended at stream offset 9,
 * which is not 4-byte aligned.  On strict-alignment MIPS the 32-bit store
 * of mhdr->len raises SIGBUS; on x86 it silently "works" (UB).
 */
#include <stdio.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>

#include "lib/mgmt_msg.h"
#include "lib/mgmt_msg_native.h"
#include "lib/stream.h"

int main(void)
{
	struct mgmt_msg_state ms;
	uint8_t p1[1] = { 0x41 };
	uint8_t p2[4] = { 0x42, 0x43, 0x44, 0x45 };
	size_t endp;

	fprintf(stderr, "sizeof(mgmt_msg_hdr)=%zu align=%zu marker=%zu len=%zu\n",
		sizeof(struct mgmt_msg_hdr), (size_t)__alignof__(struct mgmt_msg_hdr),
		offsetof(struct mgmt_msg_hdr, marker), offsetof(struct mgmt_msg_hdr, len));
	fprintf(stderr, "sizeof(mgmt_msg_header)=%zu align=%zu refer_id=%zu req_id=%zu\n",
		sizeof(struct mgmt_msg_header), (size_t)__alignof__(struct mgmt_msg_header),
		offsetof(struct mgmt_msg_header, refer_id), offsetof(struct mgmt_msg_header, req_id));
	fprintf(stderr, "sizeof(struct stream)=%zu data_off=%zu endp_off=%zu\n",
		sizeof(struct stream), offsetof(struct stream, data), offsetof(struct stream, endp));
	fflush(stderr);

	mgmt_msg_init(&ms, 4096, 16, 65536, "align-probe");
	if (mgmt_msg_send_msg(&ms, MGMT_MSG_VERSION_NATIVE, p1, sizeof(p1), NULL, false) < 0)
		return 2;
	endp = stream_get_endp(ms.outs);
	fprintf(stderr, "after msg1: base=%p endp=%zu endp_mod4=%zu next_hdr=%p\n",
		(void *)STREAM_DATA(ms.outs), endp, endp % 4,
		(void *)(STREAM_DATA(ms.outs) + endp));
	fflush(stderr);

	/* header for msg2 will be appended at offset 9 */
	if (mgmt_msg_send_msg(&ms, MGMT_MSG_VERSION_NATIVE, p2, sizeof(p2), NULL, false) < 0)
		return 3;

	endp = stream_get_endp(ms.outs);
	fprintf(stderr, "after msg2: endp=%zu bytes=", endp);
	for (size_t i = 0; i < endp; i++)
		fprintf(stderr, "%02x", STREAM_DATA(ms.outs)[i]);
	fprintf(stderr, "\n");
	fflush(stderr);
	return 0;
}
