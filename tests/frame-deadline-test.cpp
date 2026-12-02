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
    for (int fps=30; fps<=360; ++fps) {
        const double period=1.0/fps;
        double last=0, ready=10;
        for (int pair=0; pair<1000; ++pair) {
            const double first=pairStartTime(ready,last,period);
            assert(first>=ready && first>=last+period-1e-10);
            last=first+period;
            ready=last+period+(pair%2 ? -.003 : .003);
        }
        assert(pairStartTime(42,900,period)==42);
    }
    // A game producing 48 pairs/s under a 120 FPS cap needs two equally
    // spaced 96 Hz slots, including when submission needs a few ms of lead.
    for(bool adaptive : {false,true}){
        const double actual=1./96, minimum=1./120;
        double previous=0, spacing=minimum;
        for(int pair=0;pair<200;++pair){
            double ready=100+pair*2*actual;
            spacing=nextPairSpacing(ready,previous,spacing,minimum,adaptive);
            double first=pairStartTime(ready+displayHandoffLead(spacing,adaptive),previous,spacing);
            if(pair>100){
                assert(std::abs(first-previous-actual)<.00001);
                assert(std::abs(spacing-actual)<.00001);
            }
            previous=first+spacing;
        }
    }
    for (int cap=1;cap<=360;++cap) {
        assert(canDoublePresent(cap,48,165)==(cap>=24 && cap<=48));
        assert(canDoublePresent(cap,48,60)==(cap>=24 && cap<=30));
        assert(!canDoublePresent(cap,0,120));
    }
    assert(!canDoublePresent(40,90,60));
    assert(!canDoublePresent(0,48,165));
    assert(useOrderedRepeats(31,48,165) && useOrderedRepeats(40,48,165));
    assert(!useOrderedRepeats(47,48,165) && !useOrderedRepeats(40,0,165));
    assert(!useOrderedRepeats(30,48,60) && !useOrderedRepeats(80,48,165));
    for(bool helps : {false,true}){
        AdaptiveCadenceTrial trial;
        const double period=1./49;
        double target=10;
        for(int i=0;i<100;++i){
            target+=period;
            const double phase=(i%2 ? .002 : -.002);
            trial.observe(target,target+(helps && trial.repeats ? 0 : phase),period);
        }
        assert(trial.repeats==helps && trial.accepted==helps);
        if(helps){
            for(int i=0;i<10;++i){
                target+=2*period;
                trial.observe(target,target,period);
            }
            assert(!trial.repeats);
        }else assert(trial.cooldown>0);
    }
    AdaptiveCadenceTrial steady;
    for(int i=0;i<200;++i)steady.observe(10+i*.02,10+i*.02+.0003,.02);
    assert(!steady.repeats && steady.baseline==0);
    assert(frameDeadline(10,NAN,40)==10.025);
    puts("PASS 33,100,000 schedules, including stalls and poisoned future deadlines");
}
