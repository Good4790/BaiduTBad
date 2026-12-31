#include <stdio.h>
#include <stdlib.h>
#include "btb_proto.h"
static void w_varint(pb_buf *b, uint64_t v){pb_buf_append_varint(b,v);}
static void w_tag(pb_buf *b,uint32_t no,uint8_t w){w_varint(b,((uint64_t)no<<3)|w);}
static void w_msg(pb_buf *b,uint32_t no,pb_buf*m){w_tag(b,no,2);w_varint(b,m->len);pb_buf_append(b,m->p,m->len);}
static void w_str(pb_buf *b,uint32_t no,const char*s){w_tag(b,no,2);w_varint(b,strlen(s));pb_buf_append(b,s,strlen(s));}
static pb_buf mk(void){pb_buf b;pb_buf_init(&b);return b;}
int main(void){
  pb_buf kv=mk(); w_str(&kv,1,"is_live_card"); w_str(&kv,2,"1");
  pb_buf feed=mk(); w_msg(&feed,5,&kv);
  pb_buf item=mk(); w_msg(&item,2,&feed);
  pb_buf fl=mk(); w_msg(&fl,2,&item);
  pb_buf pd=mk(); w_msg(&pd,2,&fl);
  pb_buf data=mk(); w_msg(&data,126,&pd); w_msg(&data,7,&item);
  pb_buf root=mk(); w_msg(&root,2,&data);
  printf("kv lookup=%d\n", pb_repeated_has_kv(feed.p,feed.len,5,1,2,"is_live_card","1"));
  btb_opts o={1}; pb_buf out=mk();
  int rc=btb_proto_rewrite(BTB_PROTO_FRS_PAGE,root.p,root.len,&o,&out);
  printf("rc=%d\n",rc);
  const uint8_t*d=NULL;size_t dl=0; pb_get_msg(out.p,out.len,2,&d,&dl);
  printf("data len=%zu thread7=%d page126=%d\n",dl,pb_count(d,dl,7),pb_count(d,dl,126));
  const uint8_t*p126=NULL;size_t l126=0; pb_get_msg(d,dl,126,&p126,&l126);
  const uint8_t*pfl=NULL;size_t lfl=0; pb_get_msg(p126,l126,2,&pfl,&lfl);
  printf("feedlist entries=%d\n", pb_count(pfl,lfl,2));
  return 0;
}
