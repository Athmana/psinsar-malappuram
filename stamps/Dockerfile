FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    octave octave-signal snaphu triangle-bin tcsh gawk g++ make git ca-certificates
COPY . /opt/stamps-run
RUN git clone https://github.com/dbekaert/StaMPS /opt/StaMPS && cd /opt/StaMPS \
    && git checkout c159eb8 && git apply /opt/stamps-run/stamps_octave_fixes.patch \
    && make -C src && make -C src install
ENTRYPOINT ["/opt/stamps-run/run_stamps.sh"]
CMD ["/data/INSAR_20260324", "/out"]
