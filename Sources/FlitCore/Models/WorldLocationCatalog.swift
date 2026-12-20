import Foundation

/// Curated geographic location with IANA time zone and coordinates, shared by the
/// two-stage `Time` world-clock action and the `Weather` forecast action.
public struct WorldLocation: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let city: String
    public let country: String
    public let countryCode: String
    public let aliases: [String]
    public let timeZoneIdentifier: String
    public let latitude: Double
    public let longitude: Double
    public let isPopular: Bool

    public init(
        id: String,
        city: String,
        country: String,
        countryCode: String,
        aliases: [String] = [],
        timeZoneIdentifier: String,
        latitude: Double,
        longitude: Double,
        isPopular: Bool = false
    ) {
        self.id = id
        self.city = city
        self.country = country
        self.countryCode = countryCode
        self.aliases = aliases
        self.timeZoneIdentifier = timeZoneIdentifier
        self.latitude = latitude
        self.longitude = longitude
        self.isPopular = isPopular
    }

    public var displayName: String {
        city.caseInsensitiveCompare(country) == .orderedSame ? city : "\(city), \(country)"
    }
}

/// Fast in-memory catalog of 125+ major world cities and countries across every continent.
/// Precomputes `PreparedSearchEntry` fields once for sub-0.5ms zero-I/O queries.
public enum WorldLocationCatalog {
    private struct IndexedLocation: Sendable {
        let location: WorldLocation
        let cityEntry: PreparedSearchEntry
        let countryEntry: PreparedSearchEntry
        let aliasEntries: [PreparedSearchEntry]
    }

    /// Full catalog ordered with popular hubs first, covering Europe, North America,
    /// South America, Asia, Middle East, Africa, and Oceania.
    public static let allLocations: [WorldLocation] = [
        // Popular Global Hubs (shown first on empty query)
        WorldLocation(id: "london", city: "London", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "britain", "england", "great britain", "gmt", "bst"], timeZoneIdentifier: "Europe/London", latitude: 51.5072, longitude: -0.1276, isPopular: true),
        WorldLocation(id: "new-york", city: "New York", country: "United States", countryCode: "US", aliases: ["nyc", "ny", "usa", "us", "america", "manhattan", "est", "edt", "et"], timeZoneIdentifier: "America/New_York", latitude: 40.7128, longitude: -74.0060, isPopular: true),
        WorldLocation(id: "san-francisco", city: "San Francisco", country: "United States", countryCode: "US", aliases: ["sf", "bay area", "california", "usa", "pst", "pdt", "pt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 37.7749, longitude: -122.4194, isPopular: true),
        WorldLocation(id: "tokyo", city: "Tokyo", country: "Japan", countryCode: "JP", aliases: ["jp", "jst", "nippon"], timeZoneIdentifier: "Asia/Tokyo", latitude: 35.6762, longitude: 139.6503, isPopular: true),
        WorldLocation(id: "paris", city: "Paris", country: "France", countryCode: "FR", aliases: ["fr", "cet", "cest"], timeZoneIdentifier: "Europe/Paris", latitude: 48.8566, longitude: 2.3522, isPopular: true),
        WorldLocation(id: "berlin", city: "Berlin", country: "Germany", countryCode: "DE", aliases: ["de", "deutschland", "cet", "cest"], timeZoneIdentifier: "Europe/Berlin", latitude: 52.5200, longitude: 13.4050, isPopular: true),
        WorldLocation(id: "singapore", city: "Singapore", country: "Singapore", countryCode: "SG", aliases: ["sg", "sgt"], timeZoneIdentifier: "Asia/Singapore", latitude: 1.3521, longitude: 103.8198, isPopular: true),
        WorldLocation(id: "sydney", city: "Sydney", country: "Australia", countryCode: "AU", aliases: ["au", "nsw", "aest", "aedt"], timeZoneIdentifier: "Australia/Sydney", latitude: -33.8688, longitude: 151.2093, isPopular: true),
        WorldLocation(id: "dubai", city: "Dubai", country: "United Arab Emirates", countryCode: "AE", aliases: ["uae", "ae", "gst", "emirates"], timeZoneIdentifier: "Asia/Dubai", latitude: 25.2048, longitude: 55.2708, isPopular: true),
        WorldLocation(id: "los-angeles", city: "Los Angeles", country: "United States", countryCode: "US", aliases: ["la", "socal", "hollywood", "california", "pst", "pdt", "pt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 34.0522, longitude: -118.2437, isPopular: true),
        WorldLocation(id: "hong-kong", city: "Hong Kong", country: "Hong Kong", countryCode: "HK", aliases: ["hk", "hkt"], timeZoneIdentifier: "Asia/Hong_Kong", latitude: 22.3193, longitude: 114.1694, isPopular: true),
        WorldLocation(id: "toronto", city: "Toronto", country: "Canada", countryCode: "CA", aliases: ["ca", "ontario", "et", "est", "edt"], timeZoneIdentifier: "America/Toronto", latitude: 43.6532, longitude: -79.3832, isPopular: true),
        WorldLocation(id: "amsterdam", city: "Amsterdam", country: "Netherlands", countryCode: "NL", aliases: ["nl", "holland", "dutch", "cet"], timeZoneIdentifier: "Europe/Amsterdam", latitude: 52.3676, longitude: 4.9041, isPopular: true),
        WorldLocation(id: "seoul", city: "Seoul", country: "South Korea", countryCode: "KR", aliases: ["korea", "kr", "kst"], timeZoneIdentifier: "Asia/Seoul", latitude: 37.5665, longitude: 126.9780, isPopular: true),
        WorldLocation(id: "mumbai", city: "Mumbai", country: "India", countryCode: "IN", aliases: ["in", "bombay", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 19.0760, longitude: 72.8777, isPopular: true),

        // Europe
        WorldLocation(id: "manchester", city: "Manchester", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "england"], timeZoneIdentifier: "Europe/London", latitude: 53.4808, longitude: -2.2426),
        WorldLocation(id: "edinburgh", city: "Edinburgh", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "scotland"], timeZoneIdentifier: "Europe/London", latitude: 55.9533, longitude: -3.1883),
        WorldLocation(id: "birmingham", city: "Birmingham", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "england"], timeZoneIdentifier: "Europe/London", latitude: 52.4862, longitude: -1.8904),
        WorldLocation(id: "bristol", city: "Bristol", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "england"], timeZoneIdentifier: "Europe/London", latitude: 51.4545, longitude: -2.5879),
        WorldLocation(id: "glasgow", city: "Glasgow", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "scotland"], timeZoneIdentifier: "Europe/London", latitude: 55.8642, longitude: -4.2518),
        WorldLocation(id: "belfast", city: "Belfast", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "northern ireland"], timeZoneIdentifier: "Europe/London", latitude: 54.5973, longitude: -5.9301),
        WorldLocation(id: "cardiff", city: "Cardiff", country: "United Kingdom", countryCode: "GB", aliases: ["uk", "wales"], timeZoneIdentifier: "Europe/London", latitude: 51.4816, longitude: -3.1791),
        WorldLocation(id: "dublin", city: "Dublin", country: "Ireland", countryCode: "IE", aliases: ["ie", "eire"], timeZoneIdentifier: "Europe/Dublin", latitude: 53.3498, longitude: -6.2603),
        WorldLocation(id: "madrid", city: "Madrid", country: "Spain", countryCode: "ES", aliases: ["es", "espana", "cet"], timeZoneIdentifier: "Europe/Madrid", latitude: 40.4168, longitude: -3.7038),
        WorldLocation(id: "barcelona", city: "Barcelona", country: "Spain", countryCode: "ES", aliases: ["es", "catalonia", "bcn"], timeZoneIdentifier: "Europe/Madrid", latitude: 41.3874, longitude: 2.1686),
        WorldLocation(id: "lisbon", city: "Lisbon", country: "Portugal", countryCode: "PT", aliases: ["pt", "lisboa", "wet"], timeZoneIdentifier: "Europe/Lisbon", latitude: 38.7223, longitude: -9.1393),
        WorldLocation(id: "porto", city: "Porto", country: "Portugal", countryCode: "PT", aliases: ["pt", "oporto"], timeZoneIdentifier: "Europe/Lisbon", latitude: 41.1579, longitude: -8.6291),
        WorldLocation(id: "lyon", city: "Lyon", country: "France", countryCode: "FR", aliases: ["fr"], timeZoneIdentifier: "Europe/Paris", latitude: 45.7640, longitude: 4.8357),
        WorldLocation(id: "nice", city: "Nice", country: "France", countryCode: "FR", aliases: ["fr", "riviera"], timeZoneIdentifier: "Europe/Paris", latitude: 43.7102, longitude: 7.2620),
        WorldLocation(id: "brussels", city: "Brussels", country: "Belgium", countryCode: "BE", aliases: ["be", "bruxelles"], timeZoneIdentifier: "Europe/Brussels", latitude: 50.8503, longitude: 4.3517),
        WorldLocation(id: "rotterdam", city: "Rotterdam", country: "Netherlands", countryCode: "NL", aliases: ["nl", "holland"], timeZoneIdentifier: "Europe/Amsterdam", latitude: 51.9244, longitude: 4.4777),
        WorldLocation(id: "munich", city: "Munich", country: "Germany", countryCode: "DE", aliases: ["de", "muenchen", "munchen", "bavaria"], timeZoneIdentifier: "Europe/Berlin", latitude: 48.1351, longitude: 11.5820),
        WorldLocation(id: "frankfurt", city: "Frankfurt", country: "Germany", countryCode: "DE", aliases: ["de", "fra"], timeZoneIdentifier: "Europe/Berlin", latitude: 50.1109, longitude: 8.6821),
        WorldLocation(id: "hamburg", city: "Hamburg", country: "Germany", countryCode: "DE", aliases: ["de"], timeZoneIdentifier: "Europe/Berlin", latitude: 53.5511, longitude: 9.9937),
        WorldLocation(id: "zurich", city: "Zurich", country: "Switzerland", countryCode: "CH", aliases: ["ch", "swiss", "zuerich", "cet"], timeZoneIdentifier: "Europe/Zurich", latitude: 47.3769, longitude: 8.5417),
        WorldLocation(id: "geneva", city: "Geneva", country: "Switzerland", countryCode: "CH", aliases: ["ch", "swiss", "geneve"], timeZoneIdentifier: "Europe/Zurich", latitude: 46.2044, longitude: 6.1432),
        WorldLocation(id: "vienna", city: "Vienna", country: "Austria", countryCode: "AT", aliases: ["at", "wien"], timeZoneIdentifier: "Europe/Vienna", latitude: 48.2082, longitude: 16.3738),
        WorldLocation(id: "rome", city: "Rome", country: "Italy", countryCode: "IT", aliases: ["it", "roma", "cet"], timeZoneIdentifier: "Europe/Rome", latitude: 41.9028, longitude: 12.4964),
        WorldLocation(id: "milan", city: "Milan", country: "Italy", countryCode: "IT", aliases: ["it", "milano"], timeZoneIdentifier: "Europe/Rome", latitude: 45.4642, longitude: 9.1900),
        WorldLocation(id: "venice", city: "Venice", country: "Italy", countryCode: "IT", aliases: ["it", "venezia"], timeZoneIdentifier: "Europe/Rome", latitude: 45.4408, longitude: 12.3155),
        WorldLocation(id: "florence", city: "Florence", country: "Italy", countryCode: "IT", aliases: ["it", "firenze"], timeZoneIdentifier: "Europe/Rome", latitude: 43.7696, longitude: 11.2558),
        WorldLocation(id: "prague", city: "Prague", country: "Czechia", countryCode: "CZ", aliases: ["cz", "czech", "czech republic", "praha"], timeZoneIdentifier: "Europe/Prague", latitude: 50.0755, longitude: 14.4378),
        WorldLocation(id: "budapest", city: "Budapest", country: "Hungary", countryCode: "HU", aliases: ["hu"], timeZoneIdentifier: "Europe/Budapest", latitude: 47.4979, longitude: 19.0402),
        WorldLocation(id: "warsaw", city: "Warsaw", country: "Poland", countryCode: "PL", aliases: ["pl", "warszawa"], timeZoneIdentifier: "Europe/Warsaw", latitude: 52.2297, longitude: 21.0122),
        WorldLocation(id: "krakow", city: "Krakow", country: "Poland", countryCode: "PL", aliases: ["pl", "cracow"], timeZoneIdentifier: "Europe/Warsaw", latitude: 50.0647, longitude: 19.9450),
        WorldLocation(id: "stockholm", city: "Stockholm", country: "Sweden", countryCode: "SE", aliases: ["se", "sv"], timeZoneIdentifier: "Europe/Stockholm", latitude: 59.3293, longitude: 18.0686),
        WorldLocation(id: "copenhagen", city: "Copenhagen", country: "Denmark", countryCode: "DK", aliases: ["dk", "kobenhavn"], timeZoneIdentifier: "Europe/Copenhagen", latitude: 55.6761, longitude: 12.5683),
        WorldLocation(id: "oslo", city: "Oslo", country: "Norway", countryCode: "NO", aliases: ["no"], timeZoneIdentifier: "Europe/Oslo", latitude: 59.9139, longitude: 10.7522),
        WorldLocation(id: "helsinki", city: "Helsinki", country: "Finland", countryCode: "FI", aliases: ["fi", "eet"], timeZoneIdentifier: "Europe/Helsinki", latitude: 60.1699, longitude: 24.9384),
        WorldLocation(id: "reykjavik", city: "Reykjavik", country: "Iceland", countryCode: "IS", aliases: ["is"], timeZoneIdentifier: "Atlantic/Reykjavik", latitude: 64.1466, longitude: -21.9426),
        WorldLocation(id: "athens", city: "Athens", country: "Greece", countryCode: "GR", aliases: ["gr", "eet"], timeZoneIdentifier: "Europe/Athens", latitude: 37.9838, longitude: 23.7275),
        WorldLocation(id: "bucharest", city: "Bucharest", country: "Romania", countryCode: "RO", aliases: ["ro"], timeZoneIdentifier: "Europe/Bucharest", latitude: 44.4268, longitude: 26.1025),
        WorldLocation(id: "sofia", city: "Sofia", country: "Bulgaria", countryCode: "BG", aliases: ["bg"], timeZoneIdentifier: "Europe/Sofia", latitude: 42.6977, longitude: 23.3219),
        WorldLocation(id: "kyiv", city: "Kyiv", country: "Ukraine", countryCode: "UA", aliases: ["ua", "kiev"], timeZoneIdentifier: "Europe/Kyiv", latitude: 50.4501, longitude: 30.5234),
        WorldLocation(id: "istanbul", city: "Istanbul", country: "Turkey", countryCode: "TR", aliases: ["tr", "turkiye"], timeZoneIdentifier: "Europe/Istanbul", latitude: 41.0082, longitude: 28.9784),
        WorldLocation(id: "moscow", city: "Moscow", country: "Russia", countryCode: "RU", aliases: ["ru", "msk"], timeZoneIdentifier: "Europe/Moscow", latitude: 55.7558, longitude: 37.6173),
        WorldLocation(id: "tallinn", city: "Tallinn", country: "Estonia", countryCode: "EE", aliases: ["ee"], timeZoneIdentifier: "Europe/Tallinn", latitude: 59.4370, longitude: 24.7536),
        WorldLocation(id: "luxembourg", city: "Luxembourg", country: "Luxembourg", countryCode: "LU", aliases: ["lu"], timeZoneIdentifier: "Europe/Luxembourg", latitude: 49.6116, longitude: 6.1319),

        // North America
        WorldLocation(id: "chicago", city: "Chicago", country: "United States", countryCode: "US", aliases: ["usa", "illinois", "ct", "cst", "cdt"], timeZoneIdentifier: "America/Chicago", latitude: 41.8781, longitude: -87.6298),
        WorldLocation(id: "seattle", city: "Seattle", country: "United States", countryCode: "US", aliases: ["usa", "wa", "washington", "pt", "pst", "pdt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 47.6062, longitude: -122.3321),
        WorldLocation(id: "austin", city: "Austin", country: "United States", countryCode: "US", aliases: ["usa", "tx", "texas", "ct"], timeZoneIdentifier: "America/Chicago", latitude: 30.2672, longitude: -97.7431),
        WorldLocation(id: "boston", city: "Boston", country: "United States", countryCode: "US", aliases: ["usa", "ma", "massachusetts", "et"], timeZoneIdentifier: "America/New_York", latitude: 42.3601, longitude: -71.0589),
        WorldLocation(id: "miami", city: "Miami", country: "United States", countryCode: "US", aliases: ["usa", "fl", "florida", "et"], timeZoneIdentifier: "America/New_York", latitude: 25.7617, longitude: -80.1918),
        WorldLocation(id: "washington-dc", city: "Washington, D.C.", country: "United States", countryCode: "US", aliases: ["dc", "usa", "et"], timeZoneIdentifier: "America/New_York", latitude: 38.9072, longitude: -77.0369),
        WorldLocation(id: "denver", city: "Denver", country: "United States", countryCode: "US", aliases: ["usa", "co", "colorado", "mt", "mst", "mdt"], timeZoneIdentifier: "America/Denver", latitude: 39.7392, longitude: -104.9903),
        WorldLocation(id: "atlanta", city: "Atlanta", country: "United States", countryCode: "US", aliases: ["usa", "ga", "georgia", "et"], timeZoneIdentifier: "America/New_York", latitude: 33.7490, longitude: -84.3880),
        WorldLocation(id: "dallas", city: "Dallas", country: "United States", countryCode: "US", aliases: ["usa", "tx", "texas", "ct"], timeZoneIdentifier: "America/Chicago", latitude: 32.7767, longitude: -96.7970),
        WorldLocation(id: "houston", city: "Houston", country: "United States", countryCode: "US", aliases: ["usa", "tx", "texas", "ct"], timeZoneIdentifier: "America/Chicago", latitude: 29.7604, longitude: -95.3698),
        WorldLocation(id: "phoenix", city: "Phoenix", country: "United States", countryCode: "US", aliases: ["usa", "az", "arizona", "mst"], timeZoneIdentifier: "America/Phoenix", latitude: 33.4484, longitude: -112.0740),
        WorldLocation(id: "san-diego", city: "San Diego", country: "United States", countryCode: "US", aliases: ["usa", "ca", "california", "pt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 32.7157, longitude: -117.1611),
        WorldLocation(id: "portland", city: "Portland", country: "United States", countryCode: "US", aliases: ["usa", "or", "oregon", "pt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 45.5152, longitude: -122.6784),
        WorldLocation(id: "las-vegas", city: "Las Vegas", country: "United States", countryCode: "US", aliases: ["usa", "nv", "nevada", "vegas", "pt"], timeZoneIdentifier: "America/Los_Angeles", latitude: 36.1699, longitude: -115.1398),
        WorldLocation(id: "philadelphia", city: "Philadelphia", country: "United States", countryCode: "US", aliases: ["usa", "pa", "philly", "et"], timeZoneIdentifier: "America/New_York", latitude: 39.9526, longitude: -75.1652),
        WorldLocation(id: "honolulu", city: "Honolulu", country: "United States", countryCode: "US", aliases: ["usa", "hi", "hawaii", "hst"], timeZoneIdentifier: "Pacific/Honolulu", latitude: 21.3069, longitude: -157.8583),
        WorldLocation(id: "anchorage", city: "Anchorage", country: "United States", countryCode: "US", aliases: ["usa", "ak", "alaska", "akst"], timeZoneIdentifier: "America/Anchorage", latitude: 61.2181, longitude: -149.9003),
        WorldLocation(id: "vancouver", city: "Vancouver", country: "Canada", countryCode: "CA", aliases: ["ca", "bc", "pt"], timeZoneIdentifier: "America/Vancouver", latitude: 49.2827, longitude: -123.1207),
        WorldLocation(id: "montreal", city: "Montreal", country: "Canada", countryCode: "CA", aliases: ["ca", "quebec", "et"], timeZoneIdentifier: "America/Toronto", latitude: 45.5017, longitude: -73.5673),
        WorldLocation(id: "calgary", city: "Calgary", country: "Canada", countryCode: "CA", aliases: ["ca", "alberta", "mt"], timeZoneIdentifier: "America/Edmonton", latitude: 51.0447, longitude: -114.0719),
        WorldLocation(id: "mexico-city", city: "Mexico City", country: "Mexico", countryCode: "MX", aliases: ["mx", "cdmx", "df"], timeZoneIdentifier: "America/Mexico_City", latitude: 19.4326, longitude: -99.1332),
        WorldLocation(id: "guadalajara", city: "Guadalajara", country: "Mexico", countryCode: "MX", aliases: ["mx"], timeZoneIdentifier: "America/Mexico_City", latitude: 20.6597, longitude: -103.3496),
        WorldLocation(id: "panama-city", city: "Panama City", country: "Panama", countryCode: "PA", aliases: ["pa"], timeZoneIdentifier: "America/Panama", latitude: 8.9824, longitude: -79.5199),
        WorldLocation(id: "san-jose-cr", city: "San José", country: "Costa Rica", countryCode: "CR", aliases: ["cr"], timeZoneIdentifier: "America/Costa_Rica", latitude: 9.9281, longitude: -84.0907),
        WorldLocation(id: "san-juan", city: "San Juan", country: "Puerto Rico", countryCode: "PR", aliases: ["pr", "ast"], timeZoneIdentifier: "America/Puerto_Rico", latitude: 18.4655, longitude: -66.1057),

        // South America
        WorldLocation(id: "sao-paulo", city: "São Paulo", country: "Brazil", countryCode: "BR", aliases: ["br", "brasil", "sao paulo", "brt"], timeZoneIdentifier: "America/Sao_Paulo", latitude: -23.5505, longitude: -46.6333),
        WorldLocation(id: "rio-de-janeiro", city: "Rio de Janeiro", country: "Brazil", countryCode: "BR", aliases: ["br", "rio", "brasil"], timeZoneIdentifier: "America/Sao_Paulo", latitude: -22.9068, longitude: -43.1729),
        WorldLocation(id: "buenos-aires", city: "Buenos Aires", country: "Argentina", countryCode: "AR", aliases: ["ar", "art"], timeZoneIdentifier: "America/Argentina/Buenos_Aires", latitude: -34.6037, longitude: -58.3816),
        WorldLocation(id: "santiago", city: "Santiago", country: "Chile", countryCode: "CL", aliases: ["cl"], timeZoneIdentifier: "America/Santiago", latitude: -33.4489, longitude: -70.6693),
        WorldLocation(id: "bogota", city: "Bogotá", country: "Colombia", countryCode: "CO", aliases: ["co", "bogota"], timeZoneIdentifier: "America/Bogota", latitude: 4.7110, longitude: -74.0721),
        WorldLocation(id: "medellin", city: "Medellín", country: "Colombia", countryCode: "CO", aliases: ["co", "medellin"], timeZoneIdentifier: "America/Bogota", latitude: 6.2442, longitude: -75.5812),
        WorldLocation(id: "lima", city: "Lima", country: "Peru", countryCode: "PE", aliases: ["pe"], timeZoneIdentifier: "America/Lima", latitude: -12.0464, longitude: -77.0428),
        WorldLocation(id: "montevideo", city: "Montevideo", country: "Uruguay", countryCode: "UY", aliases: ["uy"], timeZoneIdentifier: "America/Montevideo", latitude: -34.9011, longitude: -56.1645),

        // Middle East
        WorldLocation(id: "abu-dhabi", city: "Abu Dhabi", country: "United Arab Emirates", countryCode: "AE", aliases: ["uae", "ae", "gst"], timeZoneIdentifier: "Asia/Dubai", latitude: 24.4539, longitude: 54.3773),
        WorldLocation(id: "doha", city: "Doha", country: "Qatar", countryCode: "QA", aliases: ["qa"], timeZoneIdentifier: "Asia/Qatar", latitude: 25.2854, longitude: 51.5310),
        WorldLocation(id: "riyadh", city: "Riyadh", country: "Saudi Arabia", countryCode: "SA", aliases: ["sa", "ksa"], timeZoneIdentifier: "Asia/Riyadh", latitude: 24.7136, longitude: 46.6753),
        WorldLocation(id: "jeddah", city: "Jeddah", country: "Saudi Arabia", countryCode: "SA", aliases: ["sa", "ksa"], timeZoneIdentifier: "Asia/Riyadh", latitude: 21.4858, longitude: 39.1925),
        WorldLocation(id: "tel-aviv", city: "Tel Aviv", country: "Israel", countryCode: "IL", aliases: ["il", "tlv"], timeZoneIdentifier: "Asia/Jerusalem", latitude: 32.0853, longitude: 34.7818),
        WorldLocation(id: "jerusalem", city: "Jerusalem", country: "Israel", countryCode: "IL", aliases: ["il"], timeZoneIdentifier: "Asia/Jerusalem", latitude: 31.7683, longitude: 35.2137),
        WorldLocation(id: "amman", city: "Amman", country: "Jordan", countryCode: "JO", aliases: ["jo"], timeZoneIdentifier: "Asia/Amman", latitude: 31.9454, longitude: 35.9284),
        WorldLocation(id: "kuwait-city", city: "Kuwait City", country: "Kuwait", countryCode: "KW", aliases: ["kw"], timeZoneIdentifier: "Asia/Kuwait", latitude: 29.3759, longitude: 47.9774),
        WorldLocation(id: "muscat", city: "Muscat", country: "Oman", countryCode: "OM", aliases: ["om"], timeZoneIdentifier: "Asia/Muscat", latitude: 23.5880, longitude: 58.3829),

        // Asia
        WorldLocation(id: "osaka", city: "Osaka", country: "Japan", countryCode: "JP", aliases: ["jp", "jst"], timeZoneIdentifier: "Asia/Tokyo", latitude: 34.6937, longitude: 135.5023),
        WorldLocation(id: "kyoto", city: "Kyoto", country: "Japan", countryCode: "JP", aliases: ["jp", "jst"], timeZoneIdentifier: "Asia/Tokyo", latitude: 35.0116, longitude: 135.7681),
        WorldLocation(id: "sapporo", city: "Sapporo", country: "Japan", countryCode: "JP", aliases: ["jp", "hokkaido"], timeZoneIdentifier: "Asia/Tokyo", latitude: 43.0618, longitude: 141.3545),
        WorldLocation(id: "busan", city: "Busan", country: "South Korea", countryCode: "KR", aliases: ["korea", "kr", "kst"], timeZoneIdentifier: "Asia/Seoul", latitude: 35.1796, longitude: 129.0756),
        WorldLocation(id: "beijing", city: "Beijing", country: "China", countryCode: "CN", aliases: ["cn", "peking", "cst"], timeZoneIdentifier: "Asia/Shanghai", latitude: 39.9042, longitude: 116.4074),
        WorldLocation(id: "shanghai", city: "Shanghai", country: "China", countryCode: "CN", aliases: ["cn"], timeZoneIdentifier: "Asia/Shanghai", latitude: 31.2304, longitude: 121.4737),
        WorldLocation(id: "shenzhen", city: "Shenzhen", country: "China", countryCode: "CN", aliases: ["cn"], timeZoneIdentifier: "Asia/Shanghai", latitude: 22.5431, longitude: 114.0579),
        WorldLocation(id: "guangzhou", city: "Guangzhou", country: "China", countryCode: "CN", aliases: ["cn", "canton"], timeZoneIdentifier: "Asia/Shanghai", latitude: 23.1291, longitude: 113.2644),
        WorldLocation(id: "taipei", city: "Taipei", country: "Taiwan", countryCode: "TW", aliases: ["tw"], timeZoneIdentifier: "Asia/Taipei", latitude: 25.0330, longitude: 121.5654),
        WorldLocation(id: "bangalore", city: "Bengaluru", country: "India", countryCode: "IN", aliases: ["bangalore", "in", "blr", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 12.9716, longitude: 77.5946),
        WorldLocation(id: "new-delhi", city: "New Delhi", country: "India", countryCode: "IN", aliases: ["delhi", "in", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 28.6139, longitude: 77.2090),
        WorldLocation(id: "hyderabad", city: "Hyderabad", country: "India", countryCode: "IN", aliases: ["in", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 17.3850, longitude: 78.4867),
        WorldLocation(id: "chennai", city: "Chennai", country: "India", countryCode: "IN", aliases: ["madras", "in", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 13.0827, longitude: 80.2707),
        WorldLocation(id: "kolkata", city: "Kolkata", country: "India", countryCode: "IN", aliases: ["calcutta", "in", "ist"], timeZoneIdentifier: "Asia/Kolkata", latitude: 22.5726, longitude: 88.3639),
        WorldLocation(id: "karachi", city: "Karachi", country: "Pakistan", countryCode: "PK", aliases: ["pk", "pkt"], timeZoneIdentifier: "Asia/Karachi", latitude: 24.8607, longitude: 67.0011),
        WorldLocation(id: "dhaka", city: "Dhaka", country: "Bangladesh", countryCode: "BD", aliases: ["bd"], timeZoneIdentifier: "Asia/Dhaka", latitude: 23.8103, longitude: 90.4125),
        WorldLocation(id: "colombo", city: "Colombo", country: "Sri Lanka", countryCode: "LK", aliases: ["lk"], timeZoneIdentifier: "Asia/Colombo", latitude: 6.9271, longitude: 79.8612),
        WorldLocation(id: "kathmandu", city: "Kathmandu", country: "Nepal", countryCode: "NP", aliases: ["np"], timeZoneIdentifier: "Asia/Kathmandu", latitude: 27.7172, longitude: 85.3240),
        WorldLocation(id: "bangkok", city: "Bangkok", country: "Thailand", countryCode: "TH", aliases: ["th", "bkk"], timeZoneIdentifier: "Asia/Bangkok", latitude: 13.7563, longitude: 100.5018),
        WorldLocation(id: "chiang-mai", city: "Chiang Mai", country: "Thailand", countryCode: "TH", aliases: ["th"], timeZoneIdentifier: "Asia/Bangkok", latitude: 18.7883, longitude: 98.9853),
        WorldLocation(id: "kuala-lumpur", city: "Kuala Lumpur", country: "Malaysia", countryCode: "MY", aliases: ["my", "kl"], timeZoneIdentifier: "Asia/Kuala_Lumpur", latitude: 3.1390, longitude: 101.6869),
        WorldLocation(id: "jakarta", city: "Jakarta", country: "Indonesia", countryCode: "ID", aliases: ["id", "wib"], timeZoneIdentifier: "Asia/Jakarta", latitude: -6.2088, longitude: 106.8456),
        WorldLocation(id: "bali", city: "Bali", country: "Indonesia", countryCode: "ID", aliases: ["id", "denpasar", "ubud"], timeZoneIdentifier: "Asia/Makassar", latitude: -8.3405, longitude: 115.0920),
        WorldLocation(id: "manila", city: "Manila", country: "Philippines", countryCode: "PH", aliases: ["ph", "pht"], timeZoneIdentifier: "Asia/Manila", latitude: 14.5995, longitude: 120.9842),
        WorldLocation(id: "ho-chi-minh", city: "Ho Chi Minh City", country: "Vietnam", countryCode: "VN", aliases: ["vn", "saigon", "hcmc"], timeZoneIdentifier: "Asia/Ho_Chi_Minh", latitude: 10.8231, longitude: 106.6297),
        WorldLocation(id: "hanoi", city: "Hanoi", country: "Vietnam", countryCode: "VN", aliases: ["vn"], timeZoneIdentifier: "Asia/Ho_Chi_Minh", latitude: 21.0278, longitude: 105.8342),
        WorldLocation(id: "almaty", city: "Almaty", country: "Kazakhstan", countryCode: "KZ", aliases: ["kz"], timeZoneIdentifier: "Asia/Almaty", latitude: 43.2220, longitude: 76.8512),

        // Africa
        WorldLocation(id: "cairo", city: "Cairo", country: "Egypt", countryCode: "EG", aliases: ["eg"], timeZoneIdentifier: "Africa/Cairo", latitude: 30.0444, longitude: 31.2357),
        WorldLocation(id: "cape-town", city: "Cape Town", country: "South Africa", countryCode: "ZA", aliases: ["za", "sast"], timeZoneIdentifier: "Africa/Johannesburg", latitude: -33.9249, longitude: 18.4241),
        WorldLocation(id: "johannesburg", city: "Johannesburg", country: "South Africa", countryCode: "ZA", aliases: ["za", "joburg", "sast"], timeZoneIdentifier: "Africa/Johannesburg", latitude: -26.2041, longitude: 28.0473),
        WorldLocation(id: "nairobi", city: "Nairobi", country: "Kenya", countryCode: "KE", aliases: ["ke", "eat"], timeZoneIdentifier: "Africa/Nairobi", latitude: -1.2921, longitude: 36.8219),
        WorldLocation(id: "lagos", city: "Lagos", country: "Nigeria", countryCode: "NG", aliases: ["ng", "wat"], timeZoneIdentifier: "Africa/Lagos", latitude: 6.5244, longitude: 3.3792),
        WorldLocation(id: "casablanca", city: "Casablanca", country: "Morocco", countryCode: "MA", aliases: ["ma"], timeZoneIdentifier: "Africa/Casablanca", latitude: 33.5731, longitude: -7.5898),
        WorldLocation(id: "marrakech", city: "Marrakech", country: "Morocco", countryCode: "MA", aliases: ["ma", "marrakesh"], timeZoneIdentifier: "Africa/Casablanca", latitude: 31.6295, longitude: -7.9811),
        WorldLocation(id: "accra", city: "Accra", country: "Ghana", countryCode: "GH", aliases: ["gh"], timeZoneIdentifier: "Africa/Accra", latitude: 5.6037, longitude: -0.1870),
        WorldLocation(id: "addis-ababa", city: "Addis Ababa", country: "Ethiopia", countryCode: "ET", aliases: ["et"], timeZoneIdentifier: "Africa/Addis_Ababa", latitude: 9.0320, longitude: 38.7469),
        WorldLocation(id: "tunis", city: "Tunis", country: "Tunisia", countryCode: "TN", aliases: ["tn"], timeZoneIdentifier: "Africa/Tunis", latitude: 36.8065, longitude: 10.1815),

        // Oceania
        WorldLocation(id: "melbourne", city: "Melbourne", country: "Australia", countryCode: "AU", aliases: ["au", "vic", "aest", "aedt"], timeZoneIdentifier: "Australia/Melbourne", latitude: -37.8136, longitude: 144.9631),
        WorldLocation(id: "brisbane", city: "Brisbane", country: "Australia", countryCode: "AU", aliases: ["au", "qld", "aest"], timeZoneIdentifier: "Australia/Brisbane", latitude: -27.4705, longitude: 153.0260),
        WorldLocation(id: "perth", city: "Perth", country: "Australia", countryCode: "AU", aliases: ["au", "wa", "awst"], timeZoneIdentifier: "Australia/Perth", latitude: -31.9523, longitude: 115.8613),
        WorldLocation(id: "adelaide", city: "Adelaide", country: "Australia", countryCode: "AU", aliases: ["au", "sa", "acst"], timeZoneIdentifier: "Australia/Adelaide", latitude: -34.9285, longitude: 138.6007),
        WorldLocation(id: "auckland", city: "Auckland", country: "New Zealand", countryCode: "NZ", aliases: ["nz", "nzst", "nzdt"], timeZoneIdentifier: "Pacific/Auckland", latitude: -36.8485, longitude: 174.7633),
        WorldLocation(id: "wellington", city: "Wellington", country: "New Zealand", countryCode: "NZ", aliases: ["nz", "nzst", "nzdt"], timeZoneIdentifier: "Pacific/Auckland", latitude: -41.2865, longitude: 174.7762),
        WorldLocation(id: "christchurch", city: "Christchurch", country: "New Zealand", countryCode: "NZ", aliases: ["nz"], timeZoneIdentifier: "Pacific/Auckland", latitude: -43.5321, longitude: 172.6362),
        WorldLocation(id: "suva", city: "Suva", country: "Fiji", countryCode: "FJ", aliases: ["fj"], timeZoneIdentifier: "Pacific/Fiji", latitude: -18.1248, longitude: 178.4501)
    ]

    /// Popular global hubs returned first on empty queries.
    public static let popularLocations: [WorldLocation] = allLocations.filter(\.isPopular)

    private static let indexedLocations: [IndexedLocation] = allLocations.map { loc in
        IndexedLocation(
            location: loc,
            cityEntry: PreparedSearchEntry(loc.city),
            countryEntry: PreparedSearchEntry(loc.country),
            aliasEntries: loc.aliases.map { PreparedSearchEntry($0) }
        )
    }

    /// Searches `allLocations` by city, country, or alias in `<0.5ms` with zero I/O.
    public static func search(query: String, limit: Int = 25) -> [WorldLocation] {
        guard limit > 0 else { return [] }
        let prepared = FuzzyMatcher.prepareQuery(query)
        guard !prepared.isEmpty else {
            return Array(popularLocations.prefix(limit))
        }

        var scored: [(location: WorldLocation, score: Double)] = []
        scored.reserveCapacity(min(limit * 2, 32))

        for entry in indexedLocations {
            var bestScore: Double?

            if let cityMatch = FuzzyMatcher.match(preparedQuery: prepared, in: entry.cityEntry) {
                // City title matches rank highest.
                bestScore = cityMatch.score + (entry.location.isPopular ? 18.0 : 0.0)
            }

            if let countryMatch = FuzzyMatcher.match(preparedQuery: prepared, in: entry.countryEntry) {
                let s = countryMatch.score - 20.0 + (entry.location.isPopular ? 24.0 : 0.0)
                if bestScore == nil || s > bestScore! {
                    bestScore = s
                }
            }

            for alias in entry.aliasEntries {
                guard let aliasMatch = FuzzyMatcher.match(preparedQuery: prepared, in: alias) else { continue }
                let s = aliasMatch.score - 12.0 + (entry.location.isPopular ? 20.0 : 0.0)
                if bestScore == nil || s > bestScore! {
                    bestScore = s
                }
            }

            if let bestScore {
                scored.append((entry.location, bestScore))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.location.isPopular != rhs.location.isPopular { return lhs.location.isPopular }
            return lhs.location.city.localizedCaseInsensitiveCompare(rhs.location.city) == .orderedAscending
        }

        if scored.count > limit {
            return scored.prefix(limit).map(\.location)
        }
        return scored.map(\.location)
    }

    /// Returns the nearest catalog city within `maxKilometers` using great-circle Haversine distance.
    public static func nearestCity(
        latitude: Double,
        longitude: Double,
        maxKilometers: Double = 80
    ) -> WorldLocation? {
        var best: (location: WorldLocation, distance: Double)?
        for loc in allLocations {
            let dist = haversineKilometers(lat1: latitude, lon1: longitude, lat2: loc.latitude, lon2: loc.longitude)
            if dist <= maxKilometers && (best == nil || dist < best!.distance) {
                best = (loc, dist)
            }
        }
        return best?.location
    }

    private static func haversineKilometers(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6371.0
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180.0) * cos(lat2 * .pi / 180.0)
            * sin(dLon / 2) * sin(dLon / 2)
        let c = 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
        return r * c
    }
}
