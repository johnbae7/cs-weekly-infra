// 조회 API 부하 시험 (k6)
//
//   K6_EMAIL=... K6_PASSWORD=... k6 run -e SCENARIO=smoke loadtest/read-api.js
//   SCENARIO: smoke(기본) | load | stress | ramp
//
// - 조회(GET)만 부릅니다. 보고서 생성(LLM 호출)·전달·재알림·비밀번호 찾기(메일 발송)는 부르지 않습니다.
// - 로그인은 setup()에서 한 번만 합니다. 반복마다 로그인하면 Traefik·앱의 로그인 속도 제한(429)에 걸리고
//   보안 이벤트에 차단 기록이 쌓입니다. 토큰 유효 시간은 480분이라 시험 중 만료되지 않습니다.
// - 검토자 계정은 2단계 인증 코드가 필요해 쓸 수 없습니다. 열람 승인된(ACTIVE) 다른 역할 계정을 씁니다.
// - 계정 정보는 환경 변수로만 받습니다. 이 파일이나 저장소에 적지 않습니다.
import http from 'k6/http';
import { check, fail, sleep } from 'k6';

const BASE = __ENV.BASE_URL || 'https://cs.1pk.kr';
const SCENARIO = __ENV.SCENARIO || 'smoke';

// 열린 모델(constant/ramping-arrival-rate): 서버가 느려져도 초당 반복 수를 유지합니다.
// 반복 1회 = 요청 3개(목록·상세·추이)이므로 초당 요청 수는 rate의 약 3배입니다.
const scenarios = {
  smoke: {
    executor: 'constant-vus', vus: 1, duration: '30s',
  },
  load: {
    executor: 'constant-arrival-rate', rate: 5, timeUnit: '1s', duration: '3m',
    preAllocatedVUs: 10, maxVUs: 50,
  },
  stress: {
    executor: 'ramping-arrival-rate', startRate: 5, timeUnit: '1s',
    preAllocatedVUs: 20, maxVUs: 200,
    stages: [
      { target: 10, duration: '1m' },
      { target: 20, duration: '1m' },
      { target: 40, duration: '1m' },
      { target: 40, duration: '1m' },
      { target: 0, duration: '30s' },
    ],
  },
  // replicas 비교용: 1분마다 초당 반복을 5회씩 올림(5 → 30). 포화가 시작되면 스스로 멈춰
  // Pod 가 liveness 실패로 재시작되기 전에 끝냅니다(아래 abortRules). 결과는 "멈춘 시점의 부하"로 비교합니다.
  // maxVUs 30: 정상일 때 필요한 VU 는 반복 수 × 응답 시간(25회 × 약 0.2초 = 5개) 정도라 여유가 충분합니다.
  // 포화되면 VU 가 순식간에 30을 넘고, 그때부터 보내지 못한 반복(dropped_iterations)이 생깁니다 = 포화 신호.
  ramp: {
    executor: 'ramping-arrival-rate', startRate: 5, timeUnit: '1s',
    preAllocatedVUs: 20, maxVUs: 30,
    stages: [
      { target: 5, duration: '1m' },
      { target: 10, duration: '1m' }, { target: 10, duration: '1m' },
      { target: 15, duration: '1m' }, { target: 15, duration: '1m' },
      { target: 20, duration: '1m' }, { target: 20, duration: '1m' },
      { target: 25, duration: '1m' }, { target: 25, duration: '1m' },
      { target: 30, duration: '1m' }, { target: 30, duration: '1m' },
    ],
  },
};

if (!scenarios[SCENARIO]) {
  throw new Error(`SCENARIO는 ${Object.keys(scenarios).join('|')} 중 하나: ${SCENARIO}`);
}

// ramp 에서만. 임계값은 최근 구간이 아니라 시험 시작부터의 누적값으로 판정합니다.
// 그래서 p95·실패율만으로는 너무 늦게 멈춥니다(12/16 replicas 2 시험: 포화 약 1분 30초 뒤에야 멈춰 Pod 재시작).
// 누적값에 묻히지 않는 dropped_iterations(1건이라도 생기면)를 첫 번째 중단 조건으로 둡니다.
const abortRules = SCENARIO === 'ramp'
  ? {
    dropped_iterations: [{ threshold: 'count<1', abortOnFail: true }],
    'http_req_duration{phase:main}': [{ threshold: 'p(95)<1000', abortOnFail: true, delayAbortEval: '30s' }],
    'http_req_failed{phase:main}': [{ threshold: 'rate<0.01', abortOnFail: true, delayAbortEval: '30s' }],
  }
  : {};

export const options = {
  scenarios: { [SCENARIO]: scenarios[SCENARIO] },
  thresholds: {
    ...abortRules,
    http_req_failed: ['rate<0.01'],               // 실패율 1% 미만
    http_req_duration: ['p(95)<1000'],            // 전체 p95 1초 미만 (setup 요청 포함)
    // 태그별 줄은 임계값이 있어야 요약에 나옵니다. API별로 따로 보려고 모두 겁니다.
    'http_req_duration{api:report_list}': ['p(95)<1000'],
    'http_req_duration{api:report_detail}': ['p(95)<1500'],
    'http_req_duration{api:trends}': ['p(95)<1000'],
    'http_req_duration{phase:setup}': ['max>=0'],  // 비교용으로만 표시 (항상 통과)
  },
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

export function setup() {
  const email = __ENV.K6_EMAIL;
  const password = __ENV.K6_PASSWORD;
  if (!email || !password) fail('K6_EMAIL, K6_PASSWORD 환경 변수가 필요합니다');

  const res = http.post(`${BASE}/api/auth/login`, JSON.stringify({ email, password }), {
    headers: { 'Content-Type': 'application/json' }, tags: { api: 'login', phase: 'setup' },
  });
  if (res.status !== 200) fail(`로그인 실패: HTTP ${res.status}`);
  const body = res.json();
  if (body.mfa_required) fail('2단계 인증이 필요한 계정(검토자)입니다. 다른 역할 계정을 쓰세요');

  const headers = { Authorization: `Bearer ${body.access_token}` };
  const list = http.get(`${BASE}/api/reports`, { headers, tags: { api: 'setup_list', phase: 'setup' } });
  if (list.status !== 200) fail(`보고서 목록 실패: HTTP ${list.status}`);
  const ids = list.json('items').map((r) => r.id);
  if (ids.length === 0) fail('이 계정으로 볼 수 있는 보고서가 없습니다');
  console.log(`역할 ${body.user.role}, 볼 수 있는 보고서 ${ids.length}개`);
  return { headers, ids };
}

export default function ({ headers, ids }) {
  const id = ids[Math.floor(Math.random() * ids.length)];
  const res = http.batch([
    ['GET', `${BASE}/api/reports`, null, { headers, tags: { api: 'report_list', phase: 'main' } }],
    ['GET', `${BASE}/api/reports/${id}`, null, { headers, tags: { api: 'report_detail', phase: 'main', name: `${BASE}/api/reports/{id}` } }],
    ['GET', `${BASE}/api/trends?weeks=4`, null, { headers, tags: { api: 'trends', phase: 'main' } }],
  ]);
  check(res[0], { '목록 200': (r) => r.status === 200 });
  check(res[1], { '상세 200': (r) => r.status === 200 });
  check(res[2], { '추이 200': (r) => r.status === 200 });
  if (SCENARIO === 'smoke') sleep(1);
}
