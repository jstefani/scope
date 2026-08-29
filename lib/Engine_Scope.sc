// lib/Engine_Scope.sc
// stereo waveform capture for norns
// context.in_b → 128-sample ring per channel, 15fps OSC
// gain is display-side (lua) so freeze+trim still works

Engine_Scope : CroneEngine {
    var <synth;
    var <oscRelay;

    alloc {
        var lua = NetAddr("127.0.0.1", 10111);
        var server = context.server;

        SynthDef(\scope_cap, { |inL, inR, hop = 8|
            var bufL, bufR, phase, sigL, sigR, samplesL, samplesR, imp;

            bufL = LocalBuf(128);
            bufR = LocalBuf(128);

            sigL = LeakDC.ar(In.ar(inL, 1));
            sigR = LeakDC.ar(In.ar(inR, 1));

            phase = Phasor.ar(0, 1 / hop.max(1), 0, 128);
            BufWr.ar(sigL, bufL, phase);
            BufWr.ar(sigR, bufR, phase);

            samplesL = Array.fill(128, { |i| BufRd.kr(1, bufL, i, 1, 0) });
            samplesR = Array.fill(128, { |i| BufRd.kr(1, bufR, i, 1, 0) });

            imp = Impulse.kr(15);
            SendReply.kr(imp, '/scope', [A2K.kr(phase)] ++ samplesL ++ samplesR);
        }).add;

        server.sync;

        synth = Synth.new(\scope_cap, [
            \inL, context.in_b[0].index,
            \inR, context.in_b[1].index,
            \hop, 8
        ], context.xg);

        oscRelay = OSCFunc({ |msg|
            lua.sendMsg('/scope', *msg[3..]);
        }, '/scope', server.addr);

        this.addCommand(\hop, "f", { |msg| synth.set(\hop, msg[1]); });
        this.addCommand(\gain, "f", { |msg| });
    }

    free {
        if (synth.notNil) { synth.free };
        if (oscRelay.notNil) { oscRelay.free };
    }
}
