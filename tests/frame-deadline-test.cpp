#include "frame_deadline.hpp"
#include <cassert>
#include <cstdio>
int main(){
    for(int fps=30;fps<=360;++fps){
        double t=10000,previous=0;
        for(int i=0;i<100000;++i){
            if(i%997==0)previous=t+900;
            if(i%1009==0)t+=20;
            auto next=frameDeadline(t,previous,fps);
            assert(next>=t && next<=t+2.0/fps);
            previous=next;t+=i%2==0?0:.000001;
        }
    }
    assert(frameDeadline(10,NAN,40)==10.025);
    puts("PASS 33,100,000 schedules, including stalls and poisoned future deadlines");
}
