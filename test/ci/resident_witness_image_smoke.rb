# This script runs via stdin in the final Rails image, without booting Rails.
require "base64"
require "digest"
require "json"
require "pathname"

module Rails

  def self.root
    Pathname.pwd
  end

end

abort "smoke test must use the final image's non-root user" if Process.uid.zero?
abort "smoke test must use the installed interpreter" if ENV.key?("RESIDENT_WITNESS_PYTHON")
abort "witness must remain off" if ENV["RESIDENT_WITNESS_ENABLED"] == "1"

require Rails.root.join("app/services/resident_witness_bridge").to_s

member = Digest::SHA256.hexdigest("synthetic requested manifest")
other = Digest::SHA256.hexdigest("synthetic unrequested manifest")
# Serialized Timestamp with a single BitcoinBlockHeaderAttestation(1).
# This exercises the wire format, not a real Bitcoin commitment.
receipt = "AAWIlg1z1xkBAQE="
proofs = ResidentWitnessBridge.call(
  operation: "proofs", digests: [ member, other ], receipt: receipt, members: [ member ]
).fetch("proofs")
abort "unexpected proof members" unless proofs.keys == [ member ]

proof = Base64.strict_decode64(proofs.fetch(member))
unless proof.start_with?("\0OpenTimestamps\0".b) && proof.include?([ member ].pack("H*"))
  abort "installed bridge did not return a detached proof for the synthetic member"
end

puts "Installed resident witness bridge returned one synthetic proof without networking."
