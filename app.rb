require 'json'
require 'openssl'
require 'base64'
require 'uri'
require 'net/http'
require 'optparse'
require 'yaml'

# Parse command line arguments
options = { message: 'message.json' }
OptionParser.new do |opts|
  opts.on('-message FILE', 'Path to message JSON file') { |v| options[:message] = v }
end.parse!

message_file_path = options[:message]

# Read and validate message file
begin
  unless File.exist?(message_file_path)
    puts "Error: Message file '#{message_file_path}' not found."
    exit 1
  end

  file_content = File.read(message_file_path)
  begin
    json_data = JSON.parse(file_content)
  rescue JSON::ParserError => e
    puts "Error: '#{message_file_path}' is not a valid JSON format."
    puts "Reason: #{e.message}"
    exit 1
  end
rescue => e
  puts "Error reading file '#{message_file_path}': #{e.message}"
  exit 1
end

# Verify cause.name is not null or empty before sending
cause = json_data['cause']
if cause.nil? || cause['name'].to_s.strip.empty?
  puts "Error: 'cause name' property must not be null or empty."
  exit 1
end

# Load configuration (YAML instead of .NET JSON config)
def load_config
  config = {}
  # Try main config
  if File.exist?('ServiceBus_HttpClient.appsettings.json')
    config.merge!(JSON.parse(File.read('ServiceBus_HttpClient.appsettings.json')))
  end
  config
end

config = load_config
servicebus = config['ServiceBus'] || {}

connection_string = servicebus['ConnectionString'] or abort('ConnectionString is not configured')
queue_name = servicebus['QueueName'] or abort('QueueName is not configured')

# Parse connection string
endpoint = key_name = key = nil
connection_string.split(';').each do |part|
  endpoint = part[9..] if part.start_with?('Endpoint=')
  key_name = part[20..] if part.start_with?('SharedAccessKeyName=')
  key = part[16..] if part.start_with?('SharedAccessKey=')
end

host = endpoint.sub(%r{^sb://}, '').chomp('/')
resource_uri = "https://#{host}/#{queue_name}"

# Create SAS (Shared Access Signature) token
expiry = (Time.now.utc + 3600).to_i
string_to_sign = "#{URI.encode_www_form_component(resource_uri)}\n#{expiry}"

hmac = OpenSSL::HMAC.digest('sha256', key, string_to_sign)
signature = Base64.strict_encode64(hmac)

sas_token = "SharedAccessSignature sr=#{URI.encode_www_form_component(resource_uri)}" \
            "&sig=#{URI.encode_www_form_component(signature)}" \
            "&se=#{expiry}&skn=#{key_name}"

puts "Posting to: #{resource_uri}/messages"
puts "Message: #{file_content}"
puts "Authorization: #{sas_token}\n"

# Send message
uri = URI("#{resource_uri}/messages")
http = Net::HTTP.new(uri.host, uri.port)
http.use_ssl = true

request = Net::HTTP::Post.new(uri)
request['Authorization'] = sas_token
request['Content-Type'] = 'application/json'
request.body = file_content

response = http.request(request)

puts "Status: #{response.code} #{response.message}"
if response.is_a?(Net::HTTPSuccess)
  puts "✓ SUCCESS! JSON message sent to Service Bus Queue #{queue_name}."
else
  puts "✗ FAILED"
  puts response.body
end